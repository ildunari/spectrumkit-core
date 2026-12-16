import Testing
@testable import SpectrumCLIKit

@Test func standaloneCLIHasAName() {
    #expect(!SpectrumKitCommand.configuration.commandName!.isEmpty)
}
