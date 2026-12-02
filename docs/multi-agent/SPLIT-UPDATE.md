# Block 03 — two ZIP transport parts

1. Upload `kelvin-update-multi-agent-block-03-part-01.zip` to repository root. Wait for successful Unpack Kelvin update and deletion of the ZIP.
2. Upload `kelvin-update-multi-agent-block-03-part-02.zip` to repository root. Wait for successful unpack.
3. Follow BLOCK-03.md. No manual concatenation or workflow changes are needed. The installer accepts the original intact archive if already present; otherwise reconstructs the two parts in a private temporary directory and checks the original SHA-256 before extraction. Missing or corrupted parts fail closed. Existing installations are not overwritten.

Original upstream bundle SHA-256: 1c913f1a8f0bb3aae8fba1141104e26cde5a6c21c2f098cf0648b836a00e39e3
