"""Check native string resources and, optionally, the translations in an Xcode export."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET


IOS = Path(__file__).resolve().parent
CATALOGUES = (
    'App/Localizable.xcstrings', 'Share/Localizable.xcstrings',
    'Widget/Localizable.xcstrings', 'SharedViews/WidgetPlan.xcstrings',
)
PACKAGES = ('PlanetCore', 'PlanetTools')
NAMED_PARAMETER = re.compile(r'\$\{[A-Za-z_]\w*\}')
PLACEHOLDER = re.compile(
    r"%(?:%|(?:(?P<position>[1-9]\d*)\$)?[-+#0']*\d*(?:\.\d+)?"
    r'(?P<kind>(?:hh|ll|[hljztL])?[diouxXfFeEgGaAcCsSpn]|@))'
)
STRING_ROW = re.compile(r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;')
SWIFT_STATIC_COPY = re.compile(
    r'(?<![\w.])(?:Text|Label|Toggle|Picker|Button|Menu|GroupBox|Section|TextField|SecureField|Link|NavigationLink'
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
    r'(?:\b(?:Text|Button|Label|Menu|GuideHeading|GuideSection|ProgressView|NavigationLink|PhotosPicker)'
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


def check_catalogue(path: Path, language: str, terms: GameTerms) -> tuple[int, list[str]]:
    data = json.loads(path.read_text(encoding='utf-8'))
    if data['sourceLanguage'] != 'en' or not data['strings']:
        return 0, ['Set the catalogue source language to en and include its English keys.']

    errors = []
    for key, entry in data['strings'].items():
        localizations = entry.get('localizations', {})
        target = localizations.get(language, {})
        source = localizations.get('en', {})
        source_plural = source.get('variations', {}).get('plural')
        variants = target.get('variations', {}).get('plural', {})
        if source_plural is not None or variants:
            # Xcode can keep one source phrase and vary only the translated forms.
            source_value = source.get('stringUnit', {}).get('value', key)
            required = ('one', 'other') if language == 'de' else ('other',)
            for category in required:
                if category not in variants:
                    errors.append(f'{key!r}: add the {language} {category!r} plural.')
            for category, variant in variants.items():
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


def check_package(path: Path, language: str, terms: GameTerms) -> tuple[int, list[str]]:
    source = read_strings(path / 'en.lproj/Localizable.strings')
    table_path = path / f'{language}.lproj/Localizable.strings'
    translated = read_strings(table_path)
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
            errors.extend(terms.check(table_path, key, value, target))
    return len(source), errors


def check_static_copy() -> tuple[int, list[str]]:
    """Check common source spellings before Xcode runs. The export owns compiler extraction."""
    catalogues = {
        IOS / name: json.loads((IOS / name).read_text(encoding='utf-8'))['strings']
        for name in CATALOGUES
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


def check_shortcut_phrases(path: Path, language: str, terms: GameTerms) -> tuple[int, list[str]]:
    """Read App Shortcuts utterances and validate the iOS 16-compatible phrase table."""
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
    table_path = path / f'{language}.lproj/AppShortcuts.strings'
    translated = read_strings(table_path)
    errors = []
    for key, line in expected.items():
        target = translated.get(key, '')
        location = f'App/PlanetCompanionApp.swift:{line}'
        if not target.strip():
            errors.append(f'{location}: {key!r}: add the phrase to {table_path.relative_to(IOS)}.')
        elif problem := compatible(key, target):
            errors.append(f'{location}: {key!r}: {problem}.')
        else:
            errors.extend(f'{location}: {error}' for error in terms.check(table_path, key, key, target))
    for key in translated.keys() - expected.keys():
        errors.append(f'{table_path.relative_to(IOS)}: {key!r}: remove the phrase or restore its Swift source.')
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


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--language', default='de', help='language to check against English (default: de)')
    parser.add_argument('--xliff', type=Path, help='also check the .xliff file inside a fresh Xcode .xcloc export')
    args = parser.parse_args()
    if not re.fullmatch(r'[a-zA-Z0-9]+(?:-[a-zA-Z0-9]+)*', args.language):
        parser.error('use a language tag such as de, fr or zh-Hant')
    try:
        terms = GameTerms(IOS / 'game-terms.json', args.language)
    except (OSError, ValueError, KeyError, re.error) as error:
        parser.exit(1, f'game-terms.json: {error}\n')
    failed = False
    inputs = [(IOS / path, check_catalogue) for path in CATALOGUES] + [
        (IOS / 'Sources' / target / 'Resources', check_package) for target in PACKAGES
    ] + [(IOS / 'App', check_shortcut_phrases)]
    for path, check in inputs:
        label = path.relative_to(IOS)
        try:
            count, errors = check(path, args.language, terms)
        except (OSError, ValueError, KeyError) as error:
            count, errors = 0, [str(error)]
        if errors:
            failed = True
            for error in errors:
                print(f'{label}: {error}')
        else:
            print(f'{label}: {count} keys checked for {args.language}.')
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
            count, errors = check_xliff(args.xliff, args.language)
        except (OSError, ValueError, ET.ParseError) as error:
            count, errors = 0, [str(error)]
        if errors:
            failed = True
            for error in errors:
                print(f'{args.xliff}: {error}')
        else:
            print(f'{args.xliff}: {count} Xcode export units checked for {args.language}.')
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
