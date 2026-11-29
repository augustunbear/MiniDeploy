# MiniDeploy v2.8.1

- Dockerfile and Compose Web deployments publish to Tailscale Serve after passing health checks. HTTP uses the application's localhost port by default.
- Compose detects a single fixed localhost TCP port on the selected service. Multiple ports require an explicit choice.
- A Tailscale publication failure leaves the healthy local deployment running. MiniDeploy tracks the routes it creates and removes them when stopping the application.

# MiniDeploy v2.8.0

- Fixed the installer version check, which incorrectly expected v2.6.1 in the supplied v2.7 package.
- Expanded `doctor` to report resource and Docker/WSL status.
- Added full build logs, failure categories, and one cache-preserving retry for transient network failures.
- Built Compose images before startup and required an HTTP endpoint or selected service healthcheck.
- Added attempted restoration of the last verified Dockerfile image after failed deployment.

Limitations: Compose updates have no verified automatic rollback; databases require application-consistent backups; real Docker deployment on the target Mini PC has not been run.
