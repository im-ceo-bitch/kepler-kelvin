# Build-phase invocation fix

Source: logs_125668272935.zip, Create signed Release archive. Xcode processed the ios-arm64 XCFramework, copied and signed llama.framework inside Kelvin.app, and linked with @executable_path/Frameworks. The custom verification phase then failed because $(SRCROOT) was interpreted as shell command substitution.

The phase now uses quoted ${SRCROOT:?...} and exec /bin/bash. No other Xcode project settings or application sources were changed. The existing packaging script is unchanged.

Validation: plutil lint; bash syntax; 15 mocked-tool tests run through the actual serialized project phase (including checkout path with spaces and missing SRCROOT); negative control with original project phase reproduced the failure. These tests do not replace a real Xcode archive or device launch.
