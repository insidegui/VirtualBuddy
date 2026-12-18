import Foundation
import ArgumentParser
import FragmentZip

struct CatalogCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "catalog",
        abstract: "Manipulates the VirtualBuddy software catalog",
        subcommands: [
            BetaProfileCommand.self,
            ImageCommand.self,
            GroupCommand.self,
            MigrateCommand.self,
            LegacyGuestAppCommand.self
        ]
    )
}
