# Windows Compatibility Regression

This project includes automated and manual regression checks for Windows extraction compatibility.

## Automation

Workflow: `.github/workflows/windows-compat-regression.yml`

Coverage:

- Explorer extraction (PowerShell `Expand-Archive`)
- 7-Zip extraction (`7z x`)
- Runner matrix:
  - `windows-2019` (Windows 10 family baseline)
  - `windows-2022` (Windows 11 family baseline)

Validation rule:

- Extracted output MUST NOT contain:
  - `__MACOSX/`
  - `.DS_Store`
  - `._*`

## Local Windows Run

```powershell
./scripts/windows/regression.ps1 -ZipArchive .\fixtures\clean.zip -SevenZipArchive .\fixtures\clean7z.7z -Tool all
```

## Notes

- Explorer test validates ZIP compatibility.
- 7-Zip test validates ZIP and 7z compatibility.
