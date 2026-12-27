---
description: Versioning policy and release-consistency rules for Net-Diag
---

# Net-Diag Project Rules

## Versioning Policy

Every set of changes committed to the repository for history/diff tracking MUST increment the version number:

1. **Minor Version Bump (Minimum for Any Change):**
   - Increment the minor version (e.g., `16.2` -> `16.3`) at a minimum for **every** bug fix, threshold adjustment, test update, UI tweak, or feature addition.
   - Never push follow-up code changes under an unchanged version number.

2. **Major Version Bump (Major Revisions & Structural Changes):**
   - Increment the major version (e.g., `16.x` -> `17.0` or `17.1`) whenever making a major revision, architectural rewrite, breaking change, or repository/module structure change.

3. **Keep All Version References Synchronized:**
   - When bumping the version to `X.Y`, update every versioned artifact together before committing:
     - `src/Core/TestRegistry.ps1` (`$script:NetDiagVersion = "X.Y"`)
     - `src/Core/Installer.ps1` (default `[string]$Version = "X.Y"`)
     - `src/NetDiag.psd1` (`ModuleVersion = 'X.Y.0'`)
     - `Build-NetDiag.ps1` (default `[string]$Version = "X.Y"`)
     - Rebuild `dist/NetDiag-VX.Y.ps1` (replacing the prior version bundle in `dist/`) and regenerate `dist/Standalone-Tests/*.ps1` so all generated headers reflect `vX.Y`.
