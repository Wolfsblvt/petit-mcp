"""Check native string resources and, optionally, the translations in an Xcode export."""

import argparse
from collections import Counter
from difflib import unified_diff
from hashlib import sha256
import json
from pathlib import Path
import plistlib
import re
import tempfile
import uuid
import xml.etree.ElementTree as ET


IOS = Path(__file__).resolve().parent
DRAFTS = IOS.parents[1] / 'artifacts/ios-localization'
HELP_PAGES = IOS.parents[1] / 'docs/planet-journal'
PROJECT = Path('PlanetJournal.xcodeproj/project.pbxproj')
CATALOGUES = (
    'App/Localizable.xcstrings', 'Share/Localizable.xcstrings',
    'Widget/Localizable.xcstrings', 'SharedViews/WidgetPlan.xcstrings',
    'Widget/InfoPlist.xcstrings',
)
PACKAGES = ('PlanetCore', 'PlanetTools')
LANGUAGE_TAG = re.compile(r'[a-z]{2,3}(?:-[A-Z][a-z]{3})?(?:-(?:[A-Z]{2}|[0-9]{3}))?')
PLURAL_ORDER = ('zero', 'one', 'two', 'few', 'many', 'other')
REGIONS = re.compile(r'\bknownRegions = \(([^)]*)\);')
SHORTCUT_GROUP = re.compile(r'(isa = PBXVariantGroup; children = \()([^)]*)(\); name = AppShortcuts\.strings;)')
NAMED_PARAMETER = re.compile(r'\$\{[A-Za-z_]\w*\}')
PLACEHOLDER = re.compile(
    r"%(?:%|(?:(?P<position>[1-9]\d*)\$)?[-+#0']*\d*(?:\.\d+)?"
    r'(?P<kind>(?:hh|ll|[hljztL])?[diouxXfFeEgGaAcCsSpn]|@))'
)
STRING_ROW = re.compile(r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;')
SWIFT_STATIC_COPY = re.compile(
    r'(?<![\w.])(?:Text|Label|Toggle|Picker|Button|Menu|GroupBox|Section|TextField|SecureField|Link|NavigationLink|RoomLink'
    r'|ProgressView|ShareLink|LabeledContent|ContentUnavailableView|Summary|IntentDescription'
    r'|GuideHeading|GuideLinkLabel|GuidePaperRow|GuideCondition|GuideSection|GuideAnswer'
    r'|DatePicker|Stepper|SharePreview|DisplayRepresentation|DisclosureGroup|PhotosPicker)\s*\(\s*(?:title:\s*)?'
    r'|\bGuide(?:Reading)?Page\(\.\w+,\s*title:\s*'
    r'|@Parameter\(\s*title:\s*'
    r'|\.(?:alert|confirmationDialog|navigationTitle|accessibilityLabel|accessibilityHint|help'
    r'|accessibilityValue|configurationDisplayName|description|needsValueError)\s*\(\s*'
    r'|\bString\(localized:\s*|\b(?:LocalizedString(?:Resource|Key)|TypeDisplayRepresentation)\s*=\s*'
    r'|\bPlayerError\.message\(\w+,\s*fallback:\s*'
    r'|\b(?:requestValueDialog|shortTitle|dialog):\s*'
)
SWIFT_BRANCH_CALL = re.compile(
    r'(?:\b(?:Text|Button|Label|Menu|GuideHeading|GuideSection|ProgressView|NavigationLink|RoomLink|PhotosPicker)'
    r'|\.(?:accessibilityLabel|accessibilityHint|accessibilityValue|navigationTitle|confirmationDialog))\('
)
SWIFT_EXPRESSION_START = re.compile(r'(?<!\?)\?(?![?.])|(?<!\?)\?\?|(?<!:):(?!:)')

# These screen entry points take String arguments whose wording SwiftUI does not extract.
PLAIN_SCREEN_ARGUMENTS = {
    'LabeledContent': {'value'},
    'searchable': {'prompt'},
    'Text': {'verbatim'},
    'freshness': {'label', 'source'},
    'deadlineRow': {0, 'detail'},
    'entry': {0, 1},
    'count': {0},
    'number': {0},
    'progress': {0},
    'condition': {0},
    'countField': {0},
    'reportedCondition': {0},
    'capPicker': {0},
    'categorySection': {0},
    'goalSection': {0},
    'counterList': {0},
    'dateRow': {0},
    'marketRow': {0},
    'status': {0},
    'begin': {0},
    'step': {0},
    'postcardSide': {'heading'},
    'stage': {0},
    'license': {0},
    'craftCount': {0, 'prompt'},
    'destinationPicker': {0, 'personal'},
    'PlanetCardFact': {0, 'value'},
    'JournalImportButton': {'title'},
    'NumberField': {'title', 'spoken'},
    'ReadStarmigoButton': {'title'},
}
SCREEN_EXPRESSIONS = {
    'Text', 'Label', 'Button', 'Menu', 'GuideHeading', 'GuideSection', 'ProgressView',
    'NavigationLink', 'accessibilityLabel', 'accessibilityHint', 'accessibilityValue',
    'navigationTitle', 'confirmationDialog', 'PhotosPicker',
}
SCREEN_CALL = re.compile(
    r'\b(' + '|'.join(sorted(PLAIN_SCREEN_ARGUMENTS.keys() | SCREEN_EXPRESSIONS)) + r')\s*\('
)
ARGUMENT_LABEL = re.compile(r'\s*(\w+)\s*:(?!:)')

# These narrowly identified screen reads have a canonical default and a player rendering.
PLAYER_COPY_READ = re.compile(
    r'\b(?:CatchGuide\.leavingReport|CreatureGuide\.(?:loadDirectory|load)'
    r'|CreatureHomes\.load|CraftGuide\.answer|GiftFinder\.(?:lookup|sampleLookup)'
    r'|(?:reading|reviewed)\.shelfChanges)\s*\('
)
PLAYER_COPY_ARGUMENT = re.compile(r'\s*copy\s*:\s*\.player\s*$')


def check_player_copy_reads(path: Path, source: str) -> list[str]:
    """Check selected display-only reads without inferring the types of arbitrary Swift expressions."""
    errors = []
    cursor = 0
    while cursor < len(source):
        if skipped := skip_swift_comment_or_literal(source, cursor):
            cursor = skipped
            continue
        if not (call := PLAYER_COPY_READ.match(source, cursor)):
            cursor += 1
            continue
        start = call.end()
        while True:
            end = swift_expression_end(source, start, ',)')
            if PLAYER_COPY_ARGUMENT.fullmatch(source[start:end]):
                break
            if end == len(source) or source[end] == ')':
                line = source.count('\n', 0, cursor) + 1
                line_end = source.find('\n', end)
                tail = source[end:line_end if line_end != -1 else len(source)]
                if not re.search(r'// localization-verbatim: \S', tail):
                    errors.append(f'{path}:{line}: request copy: .player for this screen read.')
                break
            start = end + 1
        cursor = call.end()
    return errors


def swift_literal(line: str, start: int, intent_metadata: bool = False) -> tuple[str, int, bool] | None:
    """Read an ordinary double-quoted Swift literal, replacing each interpolation with a slot."""
    if not line.startswith('"', start) or line.startswith('"""', start):
        return None
    result = []
    interpolated = False
    index = start + 1
    while index < len(line):
        char = line[index]
        if char == '"':
            return ''.join(result), index + 1, interpolated
        if line.startswith('\\(', index):
            end = swift_expression_end(line, index + 2, ')')
            if end == len(line):
                return None
            argument = line[index + 2:end]
            if intent_metadata and argument == '.applicationName':
                result.append('${applicationName}')
            elif intent_metadata and (parameter := re.fullmatch(r'\\\.\$(\w+)', argument)):
                result.append('${' + parameter[1] + '}')
            else:
                interpolated = True
                result.append('\0')
            index = end + 1
            continue
        if char == '\\':
            escape = re.match(r'\\u\{([a-fA-F0-9]+)\}|\\(.)', line[index:])
            if escape is None:
                return None
            if escape[1]:
                result.append(chr(int(escape[1], 16)))
            else:
                result.append({'n': '\n', 't': '\t', 'r': '\r', '0': '\0'}.get(escape[2], escape[2]))
            index += len(escape[0])
            continue
        result.append(char)
        index += 1
    return None


def swift_expression_end(line: str, start: int, stops: str) -> int:
    """Find a delimiter at the expression's own nesting level."""
    pairs = {'(': ')', '[': ']', '{': '}'}
    stack = []
    index = start
    while index < len(line):
        char = line[index]
        if skipped := skip_swift_comment_or_literal(line, index):
            index = skipped
            continue
        if not stack and char in stops:
            break
        if char in pairs:
            stack.append(pairs[char])
        elif stack and char == stack[-1]:
            stack.pop()
        index += 1
    return index


def template_key(key: str) -> str:
    """Match the visible template and slot count. Xcode supplies the interpolation types."""
    return PLACEHOLDER.sub(lambda match: '\0' if match['kind'] else '%%', key)


def first_argument_branches(line: str):
    """Find literal operands of a single-line choice passed directly to a screen control."""
    for call in SWIFT_BRANCH_CALL.finditer(line):
        end = swift_expression_end(line, call.end(), ',)')
        argument = line[call.end():end]
        index = 0
        while index < len(argument):
            if argument[index] == '"' and (literal := swift_literal(argument, index)):
                index = literal[1]
                continue
            if argument[index] in '([{':
                close = {'(': ')', '[': ']', '{': '}'}[argument[index]]
                index = swift_expression_end(argument, index + 1, close) + 1
                continue
            if branch := SWIFT_EXPRESSION_START.match(argument, index):
                start = branch.end()
                while start < len(argument) and argument[start].isspace():
                    start += 1
                if literal := swift_literal(argument, start):
                    if re.match(r'\s*(?:[:?]|$)', argument[literal[1]:]):
                        yield literal
                    index = literal[1]
                    continue
            index += 1


def skip_swift_comment_or_literal(source: str, index: int) -> int | None:
    """Keep commented-out examples, script strings and string contents out of the call scan."""
    if source.startswith('//', index):
        end = source.find('\n', index)
        return end if end != -1 else len(source)
    if source.startswith('/*', index):
        end = source.find('*/', index + 2)
        return end + 2 if end != -1 else len(source)
    if source.startswith('"""', index) or source[index] == '#':
        delimiter = re.match(r'(#*)("""|")', source[index:index + 12])
        if delimiter and (delimiter[1] or delimiter[2] == '"""'):
            end = source.find(delimiter[2] + delimiter[1], index + len(delimiter[0]))
            if end != -1:
                return end + len(delimiter[0])
    if source[index] == '"' and (literal := swift_literal(source, index)):
        return literal[1]
    return None


def unlocalized_operands(source: str, start: int, end: int):
    """Read plain literal operands while leaving nested calls and their arguments alone."""
    index = start
    while index < end:
        if literal := swift_literal(source, index):
            prefix = source[start:index].rstrip()
            suffix = source[literal[1]:end].lstrip()
            if (not prefix or prefix.endswith(('?', ':', '+'))) and not suffix.startswith(('==', '!=')):
                yield index, literal[1], literal[0]
            index = literal[1]
        elif skipped := skip_swift_comment_or_literal(source, index):
            index = skipped
        elif source[index] == '(':
            close = swift_expression_end(source, index + 1, ')')
            # An identifier before the parenthesis means a nested call, such as String(localized:).
            prefix = source[start:index].rstrip()
            if not prefix or not (prefix[-1].isalnum() or prefix[-1] in '_.)]'):
                yield from unlocalized_operands(source, index + 1, close)
            index = close + 1
        elif source[index] in '[{':
            index = swift_expression_end(source, index + 1, ']' if source[index] == '[' else '}') + 1
        else:
            index += 1


def check_plain_screen_copy(path: Path, source: str) -> list[str]:
    """Find plain copy at known screen boundaries, including multiline calls and choices."""
    errors = []
    reported = set()
    cursor = 0
    while cursor < len(source):
        if skipped := skip_swift_comment_or_literal(source, cursor):
            cursor = skipped
            continue
        if not (call := SCREEN_CALL.match(source, cursor)):
            cursor += 1
            continue
        name = call[1]
        cursor = call.end()
        start = cursor
        position = 0
        while start < len(source):
            label = ARGUMENT_LABEL.match(source, start)
            argument = label[1] if label else position
            start = label.end() if label else start
            end = swift_expression_end(source, start, ',)')
            expression = source[start:end].strip()
            direct_string = swift_literal(expression, 0)
            composed = (
                name in SCREEN_EXPRESSIONS and argument == 0
                and not (direct_string and expression[direct_string[1]:].lstrip().startswith('+'))
                and swift_expression_end(expression, 0, '+') < len(expression)
            )
            if argument in PLAIN_SCREEN_ARGUMENTS.get(name, ()) or composed:
                for offset, literal_end, key in unlocalized_operands(source, start, end):
                    if offset in reported or not re.search(r'[a-zA-Z]', key):
                        continue
                    number = source.count('\n', 0, offset) + 1
                    line_end = source.find('\n', literal_end)
                    tail = source[literal_end:line_end if line_end != -1 else len(source)]
                    if re.search(r'// localization-verbatim: \S', tail):
                        continue
                    reported.add(offset)
                    display = key.replace('\0', '{argument}')
                    errors.append(
                        f'{path}:{number}: {display!r} reaches {name} as a plain string. '
                        'Localize it at the display boundary or use a whole localizable template.'
                    )
            if end >= len(source) or source[end] != ',':
                break
            start = end + 1
            position += 1
    return errors


def signature(text: str) -> Counter[tuple[int, str]]:
    """Apple's positional markers let translators reorder arguments without changing their types."""
    arguments: Counter[tuple[int, str]] = Counter()
    position = 1
    positional = None
    for match in PLACEHOLDER.finditer(text):
        kind = match['kind']
        if kind is None:  # %% is a literal percent.
            continue
        has_index = match['position'] is not None
        if positional is not None and positional != has_index:
            raise ValueError('use either positional arguments throughout (e.g. %2$@), or none')
        positional = has_index
        arguments[int(match['position']) if has_index else position, kind] += 1
        position += 1
    return arguments


def compatible(source: str, translated: str) -> str | None:
    if Counter(NAMED_PARAMETER.findall(source)) != Counter(NAMED_PARAMETER.findall(translated)):
        return 'keep all named parameters (for example ${applicationName})'
    try:
        if signature(source) != signature(translated):
            return f'keep the argument indexes and types from {source!r} (use %1$@, %2$lld to reorder)'
    except ValueError as error:
        return str(error)
    return None


class GameTerms:
    """Check terminology in the selected language using the repository's offline glossary."""

    def __init__(self, path: Path, language: str) -> None:
        data = json.loads(path.read_text(encoding='utf-8'))
        self.terms = []
        for name, term in data['terms'].items():
            target = term['translations'].get(language)
            if target:
                word = target['word']
                self.terms.append((
                    name, re.compile(term['english'], re.IGNORECASE), word,
                    re.compile(target.get('match', rf'\b{re.escape(word)}\b'), re.IGNORECASE),
                ))
        self.exceptions = {
            (entry['file'], entry['key'], entry['term'])
            for entry in data.get('exceptions', [])
            if entry['language'] == language and entry['reason'].strip()
        }

    def check(self, path: Path, key: str, source: str, target: str) -> list[str]:
        """Report missing preferred words for a single source and translation pair."""
        file = path.relative_to(IOS).as_posix()
        source = re.sub(r'https?://\S+', '', source)
        target = re.sub(r'https?://\S+', '', target)
        return [
            f'{key!r}: use {word!r} for {name} (game terminology).'
            for name, english, word, preferred in self.terms
            if english.search(source) and not preferred.search(target)
            and (file, key, name) not in self.exceptions
        ]


def check_catalogue(path: Path, language: str, terms: GameTerms,
                    plurals: tuple[str, ...], draft: Path | None) -> tuple[int, list[str]]:
    data = read_json(path)
    if data['sourceLanguage'] != 'en' or not data['strings']:
        return 0, ['Set the catalogue source language to en and include its English keys.']

    errors = []
    entries = data['strings']
    if draft is not None:
        entries = read_json(draft)['strings'] if draft.exists() else {}
    for key in entries.keys() - data['strings'].keys():
        errors.append(f'{key!r}: remove the draft entry or restore its English source.')
    for key, entry in data['strings'].items():
        localizations = entry.get('localizations', {})
        target = entries.get(key, {}).get('localizations', {}).get(language, {})
        source = localizations.get('en', {})
        source_plural = source.get('variations', {}).get('plural')
        variants = target.get('variations', {}).get('plural', {})
        if catalogue_has_plurals(entry) or variants:
            # Xcode can keep one source phrase and vary only the translated forms.
            source_value = source.get('stringUnit', {}).get('value', key)
            for category in plurals:
                if category not in variants:
                    errors.append(f'{key!r}: add the {language} {category!r} plural.')
            for category, variant in variants.items():
                if category not in PLURAL_ORDER:
                    errors.append(f'{key!r}: unknown plural category {category!r}.')
                    continue
                original = source_value
                if source_plural is not None:
                    original = source_plural.get(category, source_plural['other'])['stringUnit']['value']
                unit = variant.get('stringUnit', {})
                check_unit(errors, f'{key!r} ({category})', language, original, unit)
                if unit.get('value'):
                    errors.extend(f'{error} ({category})' for error in terms.check(path, key, original, unit['value']))
        else:
            original = source.get('stringUnit', {}).get('value', key)
            unit = target.get('stringUnit', {})
            check_unit(errors, repr(key), language, original, unit)
            if unit.get('value'):
                errors.extend(terms.check(path, key, original, unit['value']))
    return len(data['strings']), errors


def catalogue_has_plurals(entry: dict) -> bool:
    return any('plural' in item.get('variations', {}) for item in entry.get('localizations', {}).values())


def check_unit(errors: list[str], key: str, language: str, source: str, unit: dict) -> None:
    value = unit.get('value', '')
    if unit.get('state') != 'translated' or not value.strip():
        errors.append(f'{key}: add a {language} translation and mark it Translated in Xcode.')
    elif problem := compatible(source, value):
        errors.append(f'{key} ({language}): {problem}.')


def read_strings(path: Path) -> dict[str, str]:
    result = {}
    for index, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
        if not line.strip() or line.lstrip().startswith('//'):
            continue
        match = STRING_ROW.fullmatch(line.strip())
        if not match:
            raise ValueError(f'{path}:{index}: write one quoted "key" = "value"; pair per line.')
        key, value = map(json.loads, match.groups())
        if key in result:
            raise ValueError(f'{path}:{index}: remove the duplicate key {key!r}.')
        result[key] = value
    return result


def package_table(package: str, language: str) -> Path:
    return Path('Sources') / package / 'Resources' / f'{language}.lproj/Localizable.strings'


def package_plurals(package: str, language: str) -> Path:
    return package_table(package, language).with_suffix('.stringsdict')


def read_plurals(path: Path) -> dict:
    with path.open('rb') as resource:
        entries = plistlib.load(resource)
    if not isinstance(entries, dict):
        raise ValueError(f'{path}: use a dictionary of plural entries.')
    return entries


def check_package_plurals(path: Path, language: str, terms: GameTerms,
                          categories: tuple[str, ...], target_path: Path) -> tuple[int, list[str]]:
    source_path = path.parent.parent / 'en.lproj/Localizable.stringsdict'
    source = read_plurals(source_path)
    translated = read_plurals(target_path) if target_path.exists() else {}
    errors = [f'{key!r}: remove the {language} key or add its English plural source.'
              for key in translated.keys() - source.keys()]
    for key, entry in source.items():
        target = translated.get(key, {})
        if (not isinstance(target, dict) or target.get('NSStringLocalizedFormatKey') != '%#@count@'
                or set(target) != {'NSStringLocalizedFormatKey', 'count'}):
            errors.append(f'{key!r}: use one %#@count@ plural rule.')
            if not isinstance(target, dict):
                continue
        forms = target.get('count', {})
        if (not isinstance(forms, dict) or forms.get('NSStringFormatSpecTypeKey') != 'NSStringPluralRuleType'
                or forms.get('NSStringFormatValueTypeKey') != 'lld'):
            errors.append(f'{key!r}: keep the count rule type (NSStringPluralRuleType, lld).')
            if not isinstance(forms, dict):
                continue
        metadata = {'NSStringFormatSpecTypeKey', 'NSStringFormatValueTypeKey'}
        for category in forms.keys() - metadata - set(categories):
            errors.append(f'{key!r}: remove the unexpected {language} {category!r} plural.')
        for category in categories:
            form = forms.get(category)
            if not isinstance(form, str) or not form.strip():
                errors.append(f'{key!r}: add the {language} {category!r} plural.')
                continue
            if '%' in PLACEHOLDER.sub('', form):
                errors.append(f'{key!r} ({category}): escape literal percent signs as %%.')
                continue
            try:
                # The count selects a form even when its rendered sentence spells it out.
                # Every other argument must retain its index and type.
                expected = signature(key)
                actual = signature(form)
                del expected[1, 'lld']
                del actual[1, 'lld']
                if expected != actual:
                    errors.append(f'{key!r} ({category}): keep argument indexes and types, using %1$lld for the count.')
                    continue
            except ValueError as error:
                errors.append(f'{key!r} ({category}): {error}.')
                continue
            if language != 'en':
                english = entry['count'].get(category, entry['count']['other'])
                errors.extend(f'{error} ({category})' for error in terms.check(path, key, english, form))
    if language == 'en':
        for swift in sorted(path.parent.parent.parent.glob('*.swift')):
            for number, line in enumerate(swift.read_text(encoding='utf-8').splitlines(), 1):
                for match in re.finditer(r'\.(?:coreCount|toolsCount)\(\s*', line):
                    literal = swift_literal(line, match.end())
                    if literal and literal[0] not in source:
                        errors.append(f'{swift.name}:{number}: add {literal[0]!r} to the English plural table.')
    return len(source), errors


def shortcut_table(language: str) -> Path:
    return Path('App') / f'{language}.lproj/AppShortcuts.strings'


def check_package(path: Path, language: str, terms: GameTerms,
                  table_path: Path) -> tuple[int, list[str]]:
    source = read_strings(path / 'en.lproj/Localizable.strings')
    translated = read_strings(table_path) if table_path.exists() else {}
    errors = [f'{key!r}: remove the {language} key or add its English source.' for key in translated.keys() - source.keys()]
    for file, call in {
        'PlanetCore': [('PlayerFacingError.swift', r'\.core\(\s*')],
        'PlanetTools': [
            ('ModelExchange.swift', r'\.tools\(\s*'),
            ('ModelTurn.swift', r'\bInterruption\(\.\w+,\s*'),
        ],
    }[path.parent.name]:
        swift_file = path.parent / file
        for number, line in enumerate(swift_file.read_text(encoding='utf-8').splitlines(), 1):
            for match in re.finditer(call, line):
                literal = swift_literal(line, match.end())
                if literal and literal[0] not in source:
                    errors.append(f'{file}:{number}: add {literal[0]!r} to the English and {language} tables.')
    for key, value in source.items():
        target = translated.get(key, '')
        if not target.strip():
            errors.append(f'{key!r}: add the {language} translation in {language}.lproj/Localizable.strings.')
        elif problem := compatible(value, target):
            errors.append(f'{key!r} ({language}): {problem}.')
        else:
            errors.extend(terms.check(path / f'{language}.lproj/Localizable.strings', key, value, target))
    return len(source), errors


def check_static_copy() -> tuple[int, list[str]]:
    """Check common source spellings before Xcode runs. The export owns compiler extraction."""
    catalogues = {
        IOS / name: json.loads((IOS / name).read_text(encoding='utf-8'))['strings']
        for name in CATALOGUES if Path(name).name != 'InfoPlist.xcstrings'
    }
    templates = {table: {template_key(key) for key in entries} for table, entries in catalogues.items()}
    app = IOS / 'App/Localizable.xcstrings'
    widget = IOS / 'Widget/Localizable.xcstrings'
    sources = [
        (path, [IOS / target / 'Localizable.xcstrings'])
        for target in ('App', 'Share', 'Widget') for path in sorted((IOS / target).glob('*.swift'))
    ]
    sources.extend([
        (IOS / 'SharedViews/JournalQuickAction.swift', [app, widget]),
        (IOS / 'SharedViews/HomeScreenPlanCard.swift', [IOS / 'SharedViews/WidgetPlan.xcstrings']),
    ])
    errors = []
    count = 0
    for path, tables in sources:
        source = path.read_text(encoding='utf-8')
        for number, line in enumerate(source.splitlines(), 1):
            if line.lstrip().startswith('//'):
                continue
            literals = list(first_argument_branches(line))
            for entrypoint in SWIFT_STATIC_COPY.finditer(line):
                summary = entrypoint[0].lstrip().startswith('Summary')
                if literal := swift_literal(line, entrypoint.end(), summary):
                    key, end, _ = literal
                    remaining = line[end:].lstrip()
                    if remaining.startswith('+') and re.search(r'[a-zA-Z]', key):
                        errors.append(
                            f'{path.relative_to(IOS)}:{number}: put this composed screen text in a whole '
                            'localizable template, with the changing values as arguments.'
                        )
                    elif not remaining or remaining[0] in ',)}{;':
                        literals.append(literal)
            for key, _, interpolated in literals:
                if not re.search(r'[a-zA-Z]', key):
                    continue
                count += 1
                for table in tables:
                    candidates = templates[table] if interpolated else catalogues[table]
                    if key not in candidates:
                        display_key = key.replace('\0', '{argument}')
                        errors.append(
                            f'{path.relative_to(IOS)}:{number}: {display_key!r}: add the English key and translation '
                            f'to {table.relative_to(IOS)}, or use a verbatim initializer for an identifier.'
                        )
        errors.extend(check_plain_screen_copy(path.relative_to(IOS), source))
        errors.extend(check_player_copy_reads(path.relative_to(IOS), source))
    return count, errors


def shortcut_sources(path: Path) -> dict[str, int]:
    """Find the phrases whose English source is the App Intent declaration."""
    app_source = (path / 'PlanetCompanionApp.swift').read_text(encoding='utf-8')
    expected = {}
    for array in re.finditer(r'\bphrases:\s*\[([^\]]*)\]', app_source):
        cursor = array.start(1)
        while (start := app_source.find('"', cursor, array.end(1))) != -1:
            literal = swift_literal(app_source, start, intent_metadata=True)
            if literal is None or literal[2]:
                raise ValueError('Use a literal App Shortcut phrase with named parameters.')
            key, cursor, _ = literal
            expected[key] = app_source.count('\n', 0, start) + 1
    if not expected:
        raise ValueError('No App Shortcut phrases were found in PlanetCompanionApp.swift.')
    return expected


def check_shortcut_phrases(path: Path, language: str, terms: GameTerms,
                           table_path: Path) -> tuple[int, list[str]]:
    """Validate the iOS 16-compatible phrase table."""
    expected = shortcut_sources(path)
    translated = read_strings(table_path) if table_path.exists() else {}
    errors = []
    for key, line in expected.items():
        target = translated.get(key, '')
        location = f'App/PlanetCompanionApp.swift:{line}'
        if not target.strip():
            errors.append(f'{location}: {key!r}: add the phrase.')
        elif problem := compatible(key, target):
            errors.append(f'{location}: {key!r}: {problem}.')
        else:
            errors.extend(f'{location}: {error}' for error in terms.check(IOS / shortcut_table(language), key, key, target))
    for key in translated.keys() - expected.keys():
        errors.append(f'{key!r}: remove the phrase or restore its Swift source.')
    return len(expected), errors


def check_xliff(path: Path, language: str) -> tuple[int, list[str]]:
    """Use Xcode's extraction to find player-facing keys missing from the checked-in tables."""
    namespace = {'x': 'urn:oasis:names:tc:xliff:document:1.2'}
    files = ET.parse(path).findall('x:file', namespace)
    if not files:
        raise ValueError('Pass the XLIFF 1.2 file from the Xcode localization export.')
    errors = []
    count = 0
    for file in files:
        source_file = file.get('original', str(path))
        if file.get('target-language') != language:
            errors.append(f'{source_file}: export Xcode localization data for {language}.')
            continue
        for unit in file.findall('.//x:trans-unit', namespace):
            source = unit.find('x:source', namespace)
            if unit.get('translate') == 'no' or source is None or not ''.join(source.itertext()).strip():
                continue
            count += 1
            key = unit.get('id', ''.join(source.itertext()))
            target = unit.find('x:target', namespace)
            if (target is None or not ''.join(target.itertext()).strip()
                    or target.get('state', '').startswith('needs-') or target.get('state') == 'new'):
                errors.append(f'{source_file}: {key!r}: add or finish the {language} translation in Xcode.')
    if not count and not errors:
        raise ValueError('The Xcode export contains no translatable units.')
    return count, errors


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding='utf-8'))


def json_text(data: dict) -> str:
    return json.dumps(data, ensure_ascii=False, indent=2) + '\n'


# The made-up Neighbors, dishes and places of the sample planet. Its Wheat has no catalogue ID.
SAMPLE_NAMES = ('Orchard Friend', 'Cove Friend', 'Wheat', 'Plum Lantern', 'Sample Garden Loaf', 'Sample Wheat Crackers',
                'Sample Garden', 'Sample Brook', 'Sample Hill', 'Sample stall')


def language_file(language: str) -> Path:
    return package_table('PlanetCore', language).with_name('Language.json')


def plural_categories(path: Path) -> tuple[str, ...]:
    categories = read_json(path)['pluralCategories']
    if not isinstance(categories, list) or not valid_plurals(categories):
        raise ValueError('pluralCategories must list the locale’s cardinal categories, including other.')
    return tuple(categories)


def check_language_rules(path: Path) -> None:
    data = read_json(path)
    address = data.get('addressInstruction')
    if address is not None and not isinstance(address, str):
        raise ValueError('addressInstruction must be a sentence or null.')
    if (phrases := data.get('reminders')) is not None:
        for field in ('list', 'articles', 'datedNameTemplates'):
            if not isinstance(phrases[field], list) or not all(isinstance(item, str) and item.strip() for item in phrases[field]):
                raise ValueError(f'reminders.{field} must be a list of non-empty strings.')
        for template in phrases['datedNameTemplates']:
            if (problem := compatible('%@ on %@', template)) or '%' in PLACEHOLDER.sub('', template):
                raise ValueError(f'reminders.datedNameTemplates: {template!r}: {problem or "escape literal percent signs as %%."}')
        if not isinstance(phrases['help'], str) or not phrases['help'].strip():
            raise ValueError('reminders.help must be a non-empty phrase.')
        if not isinstance(phrases['days'], dict) or not all(
                name.strip() and type(days) is int and days >= 0 for name, days in phrases['days'].items()):
            raise ValueError('reminders.days must map words to non-negative day offsets.')
        for command, names in (
            ('cancel', {'target'}),
            ('schedule', {'target', 'day', 'hour', 'minute'}),
            ('change', {'target', 'day', 'hour', 'minute'}),
            ('incomplete', set()),
        ):
            pattern = phrases[command]
            if not isinstance(pattern, str) or not pattern.startswith('^') or (names and not pattern.endswith('$')):
                raise ValueError(f'reminders.{command} must be an anchored pattern.')
            # Keep authored patterns within the named-group syntax shared by Python and Foundation's ICU.
            regex = re.compile(re.sub(r'\(\?<([A-Za-z][A-Za-z0-9]*)>', r'(?P<\1>', pattern))
            if set(regex.groupindex) != names or regex.groups != len(names):
                expected = ', '.join(sorted(names)) or 'no fields'
                raise ValueError(f'reminders.{command} must capture {expected}.')
    names = data.get('sampleNames') or {}
    if missing := [name for name in SAMPLE_NAMES if not str(names.get(name, '')).strip()]:
        raise ValueError(f'sampleNames needs a name for {", ".join(missing)}.')
    if unknown := sorted(set(names) - set(SAMPLE_NAMES)):
        raise ValueError(f'sampleNames has no such name on the sample planet: {", ".join(unknown)}.')


# The words Ask and the Game guides search recognize, by the game's own language codes.
QUESTION_WORDS = Path('Sources/PlanetCore/game-guide-topics.json')


def game_language(language: str) -> str | None:
    """The game's code for an app language, as GameLanguage.swift maps it. The game does not speak every language."""
    if language.startswith('zh'):
        parts = re.split('[-_]', language.lower())
        # A named script decides, whatever region follows it.
        traditional = 'hant' in parts or ('hans' not in parts and not {'tw', 'hk', 'mo'}.isdisjoint(parts))
        return 'cht' if traditional else 'chs'
    source = (IOS / 'Sources/PlanetCore/GameLanguage.swift').read_text(encoding='utf-8')
    code = re.search(rf'"{re.escape(language.split("-")[0])}": \.(\w+)', source)
    return code[1] if code else None


def compact_json(value, indent: int = 0) -> str:
    """Keep each list of words on one line."""
    here, inside = '  ' * indent, '  ' * (indent + 1)
    if isinstance(value, dict) and value:
        rows = [f'{json.dumps(key, ensure_ascii=False)}: {compact_json(item, indent + 1)}' for key, item in value.items()]
    elif isinstance(value, list) and any(not isinstance(item, str) for item in value):
        rows = [compact_json(item, indent + 1) for item in value]
    else:
        return json.dumps(value, ensure_ascii=False)
    start, end = '{}' if isinstance(value, dict) else '[]'
    return f'{start}\n{inside}' + f',\n{inside}'.join(rows) + f'\n{here}{end}'


def open_question_words(english: dict) -> dict:
    """The English topics and questions with every word still to write."""
    topics = [{'aliases': [], 'title': '', 'rules': [], 'query': '', 'english': topic['english'],
               **({'chapter': True} if topic.get('chapter') else {}),
               **({'then': {'query': '', 'english': topic['then']['english']}} if topic.get('then') else {}),
               **({'action': topic['action']} if topic.get('action') else {})}
              for topic in english['topics']]
    ask = {field: {} if isinstance(value, dict) else [] for field, value in english['ask'].items()}
    ask['rules'] = [{'intent': intent, 'all': []} for intent in dict.fromkeys(rule['intent'] for rule in english['ask']['rules'])]
    return {'examples': [], 'topics': topics, 'ask': ask}


def question_word_shape(words: dict) -> list[str]:
    """Fields the app could not read. One of them would switch off the question words of every language."""
    def texts(value) -> bool:
        return isinstance(value, list) and all(isinstance(word, str) for word in value)

    def groups(value) -> bool:
        return isinstance(value, list) and all(map(texts, value))

    def table(value, fits) -> bool:
        return isinstance(value, dict) and all(map(fits, value.values()))

    wrong = [] if texts(words.get('examples', [])) else ['examples']
    for topic in words.get('topics', []):
        fits = {'aliases': texts, 'rules': lambda value: isinstance(value, list) and all(map(groups, value)),
                **dict.fromkeys(('english', 'title', 'query', 'action'), lambda value: isinstance(value, str)),
                **dict.fromkeys(('chapter', 'toolLookup'), lambda value: isinstance(value, bool)),
                'then': lambda value: table(value, lambda text: isinstance(text, str))}
        wrong += [f'{topic.get("english", "topic")}: {field}' for field, fit in fits.items() if field in topic and not fit(topic[field])]
    ask = words.get('ask', {})
    fits = {'durations': lambda value: table(value, lambda count: type(count) is int),
            **dict.fromkeys(('habitats', 'seasons'), lambda value: table(value, lambda name: isinstance(name, str))),
            'plurals': lambda value: table(value, texts),
            'rules': lambda value: isinstance(value, list) and all(
                isinstance(rule, dict) and isinstance(rule.get('intent'), str) and groups(rule.get('all'))
                and texts(rule.get('without', [])) for rule in value)}
    return wrong + [field for field, value in ask.items() if not fits.get(field, texts)(value)]


def check_question_words(path: Path, language: str) -> tuple[int, list[str]]:
    """Every topic and question the English lists recognize needs words in this language too."""
    code = game_language(language)
    english, words = read_json(IOS / QUESTION_WORDS)['eng'], read_json(path).get(code)
    if not words:
        return 0, [f'{code}: Ask and the Game guides search have no words in this language.']
    if wrong := question_word_shape(words):
        return 0, [f'{code}: {field} holds the wrong kind of value. Compare it with the English words.' for field in wrong]
    errors = []

    def is_words(value) -> bool:
        return isinstance(value, list) and bool(value) and all(isinstance(word, str) and word.strip() for word in value)

    def check_groups(groups, label: str) -> None:
        if not isinstance(groups, list) or not groups or not all(map(is_words, groups)):
            errors.append(f'{code}: {label}: each part of a rule needs at least one word.')

    if not is_words(words.get('examples')):
        errors.append(f'{code}: examples need the searches Game guides suggests.')
    topics = {}
    for topic in words.get('topics', []):
        topics.setdefault(topic['english'], topic)
        if not str(topic.get('title', '')).strip():
            errors.append(f'{code}: {topic["english"]}: title is empty.')
        if not is_words(topic.get('aliases')):
            errors.append(f'{code}: {topic["english"]}: aliases need the words people search for.')
        if any(part.get('query') == '' for part in (topic, topic.get('then') or {})):
            errors.append(f'{code}: {topic["english"]}: write the guide’s title in query, or remove the field if there is none.')
        for rule in topic.get('rules') or []:
            check_groups(rule, topic['english'])
        if topic.get('rules') == []:
            errors.append(f'{code}: {topic["english"]}: write a rule, or remove the field if the aliases are enough.')
    # Topics without rules only serve the assistant's English search.
    errors += [f'{code}: no topic for {topic["english"]}.' for topic in english['topics']
               if topic.get('rules') and topic['english'] not in topics]
    ask = words.get('ask', {})
    for field, value in english['ask'].items():
        if field != 'rules' and not ask.get(field):
            # A language without spaces or endings may honestly leave these empty.
            if field not in ('plurals', 'fillers') or field not in ask:
                errors.append(f'{code}: Ask needs {field}.')
        elif field in ('habitats', 'seasons') and (missing := set(value.values()) ^ set(ask[field].values())):
            errors.append(f'{code}: {field} must name the same places or seasons as English: {", ".join(sorted(missing))}.')
    if any('{season}' not in phrase for phrase in ask.get('seasonReferences', [])):
        errors.append(f'{code}: seasonReferences must contain {{season}}.')
    for rule in ask.get('rules', []):
        check_groups(rule['all'], f'question “{rule["intent"]}”')
    asked, known = ({rule['intent'] for rule in block.get('rules', [])} for block in (ask, english['ask']))
    errors += [f'{code}: no words for the question “{intent}”.' for intent in sorted(known - asked)]
    errors += [f'{code}: the app has no question “{intent}”.' for intent in sorted(asked - known)]
    return len(topics) + len(asked), errors


def valid_plurals(categories: list[str]) -> bool:
    return categories == [name for name in PLURAL_ORDER if name in categories] and 'other' in categories


def project_languages(project: str) -> set[str]:
    match, = REGIONS.findall(project)
    return {entry.strip().strip('"') for entry in match.split(',') if entry.strip()} - {'Base'}


def project_with_language(project: str, language: str) -> str:
    """Add the native region and the iOS 16 Shortcut variant together."""
    identifier = uuid.uuid5(uuid.NAMESPACE_URL, f'App/{language}.lproj/AppShortcuts.strings').hex[:24].upper()
    if identifier in project:
        raise ValueError(f'Xcode project already uses {identifier}.')
    ref = (
        f'\t\t{identifier} = {{ isa = PBXFileReference; lastKnownFileType = text.plist.strings; '
        f'name = "{language}"; path = "{shortcut_table(language)}"; sourceTree = "<group>"; }};\n'
    )
    (group,) = SHORTCUT_GROUP.finditer(project)
    start = project.rfind('\n', 0, group.start()) + 1
    children = group.group(2).rstrip().rstrip(',')
    project = project[:start] + ref + project[start:group.start(2)] + f'{children}, {identifier},' + project[group.end(2):]
    return REGIONS.sub(lambda match: f'knownRegions = ({match[1].rstrip().rstrip(",")}, "{language}",);', project)


def check_project(project: str, languages: set[str]) -> list[str]:
    """Find a source locale that could leak into a bundle outside the activation command."""
    errors = []
    if 'en' not in languages:
        errors.append(f'{PROJECT}: keep the English source in knownRegions.')
    for name in CATALOGUES:
        entries = read_json(IOS / name)['strings'].values()
        catalog_languages = {tag for entry in entries for tag in entry.get('localizations', {})}
        for tag in sorted(catalog_languages - languages):
            errors.append(f'{name}: {tag} is in a bundled catalogue but absent from project knownRegions. '
                          'Keep drafts in artifacts/ios-localization/.')
    resource_roots = [IOS / name for name in ('App', 'Share', 'Widget', 'SharedViews')]
    resource_roots.extend(IOS / package_table(name, 'en').parent.parent for name in PACKAGES)
    for root in resource_roots:
        for path in sorted(root.glob('*.lproj')):
            if path.stem not in languages | {'Base'}:
                errors.append(f'{path.relative_to(IOS)}: {path.stem} is in a resource directory but absent from project knownRegions.')
    (group,) = SHORTCUT_GROUP.finditer(project)
    refs = {item.strip() for item in group[2].split(',') if item.strip()}
    shortcut_refs = dict(re.findall(
        r'\b([0-9A-F]{24}) = \{ isa = PBXFileReference; [^\n]*?path = "?App/([^/"]+)\.lproj/AppShortcuts\.strings"?;',
        project,
    ))
    for tag in sorted(languages - {'en'} - {shortcut_refs.get(ref) for ref in refs}):
        errors.append(f'{PROJECT}: {tag} needs a child in the AppShortcuts.strings variant group.')
    for tag in sorted(set(shortcut_refs.values()) - languages):
        errors.append(f'{PROJECT}: {tag} references a Shortcut table but is absent from project knownRegions.')
    return errors


def prepare_language(language: str, categories: list[str], project: str, draft: Path) -> None:
    """Create editable files outside every target’s resource paths."""
    if draft.exists():
        raise ValueError(f'{draft} already exists. Keep editing its existing texts.')
    planned_project = project_with_language(project, language)
    files = {language_file(language): json_text({
        'pluralCategories': categories,
        'addressInstruction': None,
        'reminders': None,
        'sampleNames': dict.fromkeys(SAMPLE_NAMES, ''),
    })}
    if code := game_language(language):
        files[QUESTION_WORDS] = compact_json({code: open_question_words(read_json(IOS / QUESTION_WORDS)['eng'])}) + '\n'
    for name in CATALOGUES:
        data = read_json(IOS / name)
        for entry in data['strings'].values():
            english = entry.get('localizations', {}).get('en')
            open_unit = {'stringUnit': {'state': 'new', 'value': ''}}
            target = ({'variations': {'plural': dict.fromkeys(categories, open_unit)}}
                      if catalogue_has_plurals(entry) else open_unit)
            entry['localizations'] = {'en': english, language: target} if english else {language: target}
        files[Path(name)] = json_text(data)
    sources = {package_table(name, language): read_strings(IOS / package_table(name, 'en')) for name in PACKAGES}
    sources[shortcut_table(language)] = shortcut_sources(IOS / 'App')
    for path, keys in sources.items():
        rows = (f'{json.dumps(key, ensure_ascii=False)} = "";\n' for key in keys)
        files[path] = '// Empty values are open translations.\n' + ''.join(rows)
    for name in PACKAGES:
        plurals = read_plurals(IOS / package_plurals(name, 'en'))
        for entry in plurals.values():
            forms = entry['count']
            for category in PLURAL_ORDER:
                forms.pop(category, None)
            forms.update(dict.fromkeys(categories, ''))
        files[package_plurals(name, language)] = plistlib.dumps(plurals, sort_keys=False).decode('utf-8')
    files[Path('project.patch')] = ''.join(unified_diff(
        project.splitlines(keepends=True), planned_project.splitlines(keepends=True), str(PROJECT), str(PROJECT),
    ))
    draft.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=draft.parent) as temp:
        staged = Path(temp) / language
        for path, value in files.items():
            target = staged / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(value, encoding='utf-8')
        staged.rename(draft)


def enable_language(language: str, project: str, draft: Path) -> None:
    """Install a checked draft, then declare it in Xcode. Rebuild the edit against the current project."""
    changed_project = project_with_language(project, language)
    files = {}
    for name in CATALOGUES:
        data = read_json(IOS / name)
        translated = read_json(draft / name)['strings']
        for key, entry in data['strings'].items():
            entry.setdefault('localizations', {})[language] = translated[key]['localizations'][language]
        files[Path(name)] = json_text(data)
    package_files = [table(name, language) for name in PACKAGES for table in (package_table, package_plurals)]
    for path in [language_file(language), shortcut_table(language), *package_files]:
        files[path] = (draft / path).read_text(encoding='utf-8')
    if game_language(language):
        files[QUESTION_WORDS] = compact_json(read_json(IOS / QUESTION_WORDS) | read_json(draft / QUESTION_WORDS)) + '\n'
    files[PROJECT] = changed_project
    # Every changed file is tracked or new, so Git undoes an interrupted write.
    for path, value in files.items():
        target = IOS / path
        target.parent.mkdir(exist_ok=True)
        target.write_text(value, encoding='utf-8')


def check_help_pages(directory: Path, catalogue: Path, language: str) -> tuple[int, list[str]]:
    """Keep the About route and the English text reviewed by its translators in sync."""
    pages = ('privacy.md', 'support.md')
    translation = directory / language
    route = (read_json(catalogue)['strings'].get('help-page-language', {})
             .get('localizations', {}).get(language, {}).get('stringUnit', {}).get('value'))
    if route == 'en' and not translation.exists():
        return 0, []
    if route != language:
        return 0, [f'Set help-page-language to {language!r} for translated pages or to "en" for English fallback.']

    receipt = translation / 'source.sha256'
    reviewed = receipt.read_text(encoding='utf-8').splitlines() if receipt.is_file() else []
    errors = []
    for page in pages:
        target = translation / page
        if not target.is_file() or not target.read_text(encoding='utf-8').strip():
            errors.append(f'{language}/{page}: add the translated page.')
            continue
        digest = sha256((directory / page).read_bytes()).hexdigest()
        if f'{digest}  {page}' not in reviewed:
            errors.append(f'{language}/{page}: review the translation against {page} and update {language}/source.sha256.')
    return len(pages), errors


def check_language(language: str, draft: Path | None) -> bool:
    root = draft or IOS
    profile = root / language_file(language)
    try:
        terms = GameTerms(IOS / 'game-terms.json', language)
    except (OSError, ValueError, KeyError, TypeError, re.error) as error:
        print(f'game-terms.json: {error}')
        return False
    passed = True
    categories = ('other',)
    try:
        # The plurals count even while the rest of the file is still open.
        categories = plural_categories(profile)
        check_language_rules(profile)
    except (OSError, ValueError, KeyError, TypeError, re.error) as error:
        print(f'{profile.relative_to(root)}: {error}')
        passed = False
    checks = [
        (Path(name), check_catalogue, (IOS / name, language, terms, categories, draft / name if draft else None))
        for name in CATALOGUES
    ]
    checks.append((HELP_PAGES, check_help_pages, (HELP_PAGES, root / CATALOGUES[0], language)))
    for name in PACKAGES:
        table = package_table(name, language)
        checks.append((table, check_package, ((IOS / table).parent.parent, language, terms, root / table)))
        plurals = package_plurals(name, language)
        checks.append((plurals, check_package_plurals, (IOS / plurals, language, terms, categories, root / plurals)))
    table = shortcut_table(language)
    checks.append((table, check_shortcut_phrases, (IOS / 'App', language, terms, root / table)))
    if game_language(language):
        checks.append((QUESTION_WORDS, check_question_words, (root / QUESTION_WORDS, language)))
    for label, check, arguments in checks:
        try:
            count, errors = check(*arguments)
        except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException, ET.ParseError) as error:
            count, errors = 0, [str(error)]
        if errors:
            passed = False
            for error in errors:
                print(f'{label}: {error}')
        else:
            print(f'{label}: {count} keys checked for {language}.')
    return passed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--language', help='check a shipped language or a prepared draft (default: all shipped translations)')
    mode.add_argument('--prepare', metavar='TAG', help='create an unbundled draft in artifacts/ios-localization')
    mode.add_argument('--enable', metavar='TAG', help='bundle a draft only after the offline checks pass')
    parser.add_argument('--plurals', help='cardinal categories in zero,one,two,few,many,other order for --prepare')
    parser.add_argument('--xliff', type=Path, help='also check the .xliff file inside a fresh Xcode .xcloc export')
    args = parser.parse_args()
    language = args.language or args.prepare or args.enable
    if language and not LANGUAGE_TAG.fullmatch(language):
        parser.error('use an app language tag such as fr, pt-BR or zh-Hant')
    if language == 'en':
        parser.error('English is the source language')
    if args.xliff and not (args.language or args.enable):
        parser.error('--xliff needs --language or --enable')
    if bool(args.prepare) != bool(args.plurals):
        parser.error('--prepare needs --plurals, for example --prepare fr --plurals one,many,other')
    draft = DRAFTS / language if language else None
    try:
        project = (IOS / PROJECT).read_text(encoding='utf-8')
        languages = project_languages(project)
        if (args.prepare or args.enable) and language in languages:
            parser.error(f'{language} is already declared in the Xcode project')
        if args.prepare:
            categories = args.plurals.split(',')
            if not valid_plurals(categories):
                parser.error('--plurals must list the locale’s cardinal categories, in order, including other')
            prepare_language(language, categories, project, draft)
            print(f'Prepared {draft}. Empty strings and New catalogue entries are open.')
            return 0
        if language and language not in languages and not draft.is_dir():
            parser.error(f'{language} has no draft. Run --prepare first.')
        project_errors = check_project(project, languages)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f'{error}\n')
    for error in project_errors:
        print(error)
    failed = bool(project_errors)
    english_terms = GameTerms(IOS / 'game-terms.json', 'en')
    for package in PACKAGES:
        path = IOS / package_plurals(package, 'en')
        try:
            count, errors = check_package_plurals(path, 'en', english_terms, ('one', 'other'), path)
        except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException, ET.ParseError) as error:
            count, errors = 0, [str(error)]
        if not errors:
            print(f'{path.relative_to(IOS)}: {count} keys checked for en.')
        for error in errors:
            print(f'{path.relative_to(IOS)}: {error}')
        failed |= bool(errors)
    for tag in [language] if language else sorted(languages - {'en'}):
        failed |= not check_language(tag, None if tag in languages else draft)
    if not failed:
        count, errors = check_static_copy()
        if errors:
            failed = True
            for error in errors:
                print(error)
        else:
            print(f'{count} Swift source literals and templates checked against their catalogues.')
    if args.xliff:
        try:
            count, errors = check_xliff(args.xliff, language)
        except (OSError, ValueError, ET.ParseError) as error:
            count, errors = 0, [str(error)]
        if errors:
            failed = True
            for error in errors:
                print(f'{args.xliff}: {error}')
        else:
            print(f'{args.xliff}: {count} Xcode export units checked for {language}.')
    if args.enable and not failed:
        try:
            enable_language(language, project, draft)
        except (OSError, ValueError, KeyError) as error:
            parser.exit(1, f'{error}\n')
        print(f'Enabled {language} in the app, extensions and packages. Review the diff before committing.')
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
