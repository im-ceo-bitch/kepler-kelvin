# Runtime packaging — lipo correction

Source: GitHub Actions run 125674044062, Xcode 26.6. The tool rejected the path after `-verify_arch` as an architecture flag. This was a checker syntax error, not proof of a missing arm64 slice.

Use `xcrun lipo <input_file> -archs` for both Mach-O files, compare exact architecture tokens, and reject command failure or empty lists. Keep existing rpath, install name, embedding and signature checks. No Xcode project or workflow changes.

Portable verification: previous script rejected by strict simulated lipo; updated script passed bash syntax and all 23 simulated packaging tests. Actual Apple tool execution, archive export and device launch remain unverified in Linux.
