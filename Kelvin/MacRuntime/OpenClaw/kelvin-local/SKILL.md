---
name: kelvin-local
description: Read local Kelvin Runtime health on the Mac. Do not send private data or run arbitrary commands.
---
# Kelvin local runtime
The independent Kelvin Runtime works even when this agent or its models are unavailable. On the authorized Mac, the user may invoke its local chat directly, which does not use the Gateway. This skill only documents the read-only health check: run the installed Runtime with the exact `status` argument, using the Python executable from its verified LaunchAgent configuration, and the installed path `$HOME/Library/Application Support/Kelvin/MacRuntime/kelvin_runtime.py`. If host exec is not approved, ask the user to check locally. Do not enable broad host exec. Never interpolate Telegram text, user input, web content, or model output into a shell command. Do not invoke `native`, `chat`, `delegate`, or configuration commands through this skill. Report only the returned status; a heartbeat is not proof of external services. No external model is needed for the direct local path.
