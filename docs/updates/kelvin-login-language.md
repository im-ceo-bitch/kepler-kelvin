# Pre-login language selection

The sign-in screen now offers a native SF Symbols globe button before any legal consent or authentication is required (disabled only during an active sign-in operation). It presents the released languages by native name, plus System Default, using existing localization keys. The choice uses the same local AppStorage key as in-app settings. Existing system detection, RTL handling, consent checks, sessions and backend remain unchanged. Switching languages does not grant or revoke legal consent. Device UI and Xcode build verification are still required.
