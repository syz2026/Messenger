import Foundation
import ReplyLocalCore

// Test runner. Add new test functions here as the suite grows.
print("Running ReplyLocal test suite…\n")

runDecoderTests()
runIngestionTests()
runChatDBOpenModesTests()
runPermissionsTests()
runModelTests()
runGenerationTests()
runQwenTests()
runDraftParserTests()
runDraftStreamParserTests()
runVisionParsingTests()
runMultiDraftTests()
runFMTests()
runHandoffTests()
runSharedTextHandoffTests()
runShareInboxTests()
runNetworkPrivacyTests()
runDiagnosticsAndDownloaderTests()
runResumableDownloaderCancellationTests()

T.finish()
