/// A failure with wording for the player. Tool callers can keep using the original error.
public protocol PlayerFacingError: Error {
    var playerMessage: String { get }
}

extension CatalogueReader.Failure: PlayerFacingError {
    public var playerMessage: String { message(copy: .player) }
}

extension SeedPlanting.Problem: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .emptyName:
            AdviceLanguage.player.core("Choose a crop for each planting target.")
        case .repeatedTarget:
            AdviceLanguage.player.core("Put the whole planting target for each crop in one row.")
        case .repeatedCount:
            AdviceLanguage.player.core("Enter your seed count once per crop.")
        }
    }
}

extension VoyageGuide.InvalidReport: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .inputs:
            AdviceLanguage.player.core("Check the anchor and landing counts. Use whole numbers and choose the charts and crew you saw.")
        case .time:
            AdviceLanguage.player.core("Choose when you checked the voyage. Pick a time in the past, or leave it blank.")
        }
    }
}

extension CropFieldReport.InvalidReport: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .tiles:
            AdviceLanguage.player.core("Mark the squares you checked in the bed.")
        case .duplicateTile:
            AdviceLanguage.player.core("Each square needs one reading. Check any square you marked twice.")
        case .tileContents:
            AdviceLanguage.player.core("Choose a crop and grade only for a square where a plant can grow.")
        case .counts:
            AdviceLanguage.player.core("Check the counts and Farming Skill level. Use zero or more for counts and at least 1 for the level.")
        case .time:
            AdviceLanguage.player.core("Choose when you checked the bed. Pick a time in the past, or leave it blank.")
        case .future:
            AdviceLanguage.player.core("The bed reading is dated after this plan. Check when you took it before trying again.")
        case .savedField:
            AdviceLanguage.player.core("Choose a planet, name the bed and crop, and mark at least one square you checked.")
        case .changed:
            AdviceLanguage.player.core("This bed reading has changed. Open it again before replacing or removing it.")
        }
    }
}

extension DailyGuide.Checklist.ReportError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalid:
            AdviceLanguage.player.core("Enter a task name. Leave the set blank or enter a whole number above zero.")
        case .duplicate:
            AdviceLanguage.player.core("That task is already on this board. Check its set number or reopen the checklist.")
        }
    }
}

extension NeighborRequestError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalidReport:
            AdviceLanguage.player.core("Choose a planet and a Neighbor, then enter what they asked for in the game.")
        case .changedReport:
            AdviceLanguage.player.core("That request has changed. Reopen it before making a correction.")
        }
    }
}

extension NeighborBondError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalidReport:
            AdviceLanguage.player.core("Choose a planet and a Neighbor, then enter the Bond Level and when you saw it.")
        case .changedReport:
            AdviceLanguage.player.core("This reading has changed. Reopen it before correcting or removing it.")
        }
    }
}

extension NeighborChatError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalidReport:
            AdviceLanguage.player.core("Choose a planet and a Neighbor. Enter when you talked, or choose the day and its time zone.")
        case .changedReport:
            AdviceLanguage.player.core("This conversation entry has changed. Reopen it before making a correction.")
        }
    }
}

extension SnowfallReportError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalidReport:
            AdviceLanguage.player.core("Choose a planet and a Neighbor from the Season of Snowfall. Enter the progress you saw and, if you know it, when you checked.")
        case .changedReport:
            AdviceLanguage.player.core("This Season of Snowfall entry has changed. Reopen it before replacing or removing it.")
        }
    }
}

extension CookingReportError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalidReport:
            AdviceLanguage.player.core("Check the selected dishes, cooking counts and the time you saw them. Use a time that has already passed.")
        }
    }
}

extension PortablePlayerError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .invalidFile:
            AdviceLanguage.player.core("Couldn’t open this player export. Choose another Petit player export.")
        case .invalidExportDate:
            AdviceLanguage.player.core("The export date couldn’t be read. Keep this file and try exporting again.")
        case .missingPlanet:
            AdviceLanguage.player.core("Open the play plan for the planet you want to transfer, then import the file again.")
        }
    }
}

extension SharedFileFormat.Problem: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .foreign:
            AdviceLanguage.player.core("Choose a card, journal backup, play plan or readings file made for Dear Little Planet.")
        case .damaged:
            AdviceLanguage.player.core("This file couldn’t be read. Try opening another copy.")
        case .newer:
            AdviceLanguage.player.core("Update Dear Little Planet and open this file again.")
        case .tooLarge:
            AdviceLanguage.player.core("This file is too large to open. To bring over a whole journal, use a journal backup.")
        }
    }
}

extension PlayPlanFileError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .unreadable:
            AdviceLanguage.player.core("This play plan couldn’t be read. Choose another play-plan file from Dear Little Planet.")
        case .wrongPlan(let role):
            if let role {
                AdviceLanguage.player.core("Open the play plan for planet %@ on %@, then import this file again.", role.uid, role.serverTitle)
            } else {
                AdviceLanguage.player.core("Open My play plan from the journal home screen, then import this file again.")
            }
        case .planChanged:
            AdviceLanguage.player.core("The play plan has changed. Import the file again to compare it with your current plan.")
        case .readingsOnly(let filename):
            AdviceLanguage.player.core("Only %@ was saved in the app’s Files folder. Free up some space and try exporting the plan separately.", filename)
        }
    }
}

extension PlayGoalJournal.InputError: PlayerFacingError {
    public var playerMessage: String {
        switch self {
        case .changedPlan:
            AdviceLanguage.player.core("The play plan has changed. Reopen it before making this change.")
        case .invalidGoal:
            AdviceLanguage.player.core("Check the goal’s name and details, then try saving it again.")
        case .invalidMinutes:
            AdviceLanguage.player.core("Enter a whole number from 1 to 1440 minutes.")
        case .missingGoal, .ambiguousGoal:
            AdviceLanguage.player.core("Open your play plan and choose the goal again.")
        case .invalidVisit:
            AdviceLanguage.player.core("Check who you’re visiting and when, then try again.")
        case .invalidBagCount:
            AdviceLanguage.player.core("Check the item and enter a whole number of zero or more for the bag count.")
        case .missingGradeTable:
            AdviceLanguage.player.core("Crop grades are unavailable. Try checking the guide again when you’re online.")
        case .supersededCount:
            AdviceLanguage.player.core("There’s a newer count. Open your bag and check it before entering another.")
        case .invalidWatch:
            AdviceLanguage.player.core("Check the crop and target price before saving the price watch.")
        case .changedChecklist:
            AdviceLanguage.player.core("The checklist has changed. Reopen it and try again.")
        case .invalidChecklist:
            AdviceLanguage.player.core("Check the task and board before saving the checklist.")
        case .invalidCollectionNote:
            AdviceLanguage.player.core("Choose the collection entry and check your note before saving.")
        case .invalidPersonalStep:
            AdviceLanguage.player.core("Check the name and details of this step before saving.")
        case .invalidRecipeBook:
            AdviceLanguage.player.core("This recipe book couldn’t be read. Try opening another copy.")
        case .conflictingRecipeBook:
            AdviceLanguage.player.core("The recipe book has changed. Open it again before importing your copy.")
        case .futureRecipeBook:
            AdviceLanguage.player.core("Check the dates in the recipe book before importing it again.")
        }
    }
}
