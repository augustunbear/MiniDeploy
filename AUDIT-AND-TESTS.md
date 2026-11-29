# Verification and remaining release gates

Verified with Windows PowerShell 5.1: `tests/SmokeTest.ps1` passed parser and release checks; `manage.ps1 version` reported 2.8.0 under an isolated profile. The supplied v2.7 installer expected v2.6.1; v2.8 checks its actual version.

Not verified here: Docker Compose integration on the user's Mini PC, WSL2 resource readings, application health endpoint correctness, Tailscale routing, and data restoration. Compose rollback is not implemented. Dockerfile rollback restores an image and verifies HTTP health; it does not restore database state. Keep application-consistent backups and test on a disposable app before updating a stateful service.
