import Foundation
import ReplyLocalCore

// Test runner. Add new test functions here as the suite grows.
print("Running ReplyLocal test suite…\n")

runDecoderTests()
runIngestionTests()
runPermissionsTests()
runModelTests()
runGenerationTests()
runFMTests()
runHandoffTests()
runNetworkPrivacyTests()

T.finish()
