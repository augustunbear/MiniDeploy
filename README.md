# MiniDeploy v2.8.1 (Windows 11)

This package upgrades the installed MiniDeploy scripts. Keep a copy of `MiniDeploy/apps`, `MiniDeploy/data`, and database backups before installing.

Run in Windows PowerShell 5.1 from the extracted folder:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\SmokeTest.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\TailnetTest.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1
$M = "$HOME\MiniDeploy\scripts\manage.ps1"
& $M version
& $M doctor
& $M status -Name daily-stock-analysis
```

The installer saves prior scripts under `MiniDeploy/scripts/backup-YYYYMMDD-HHMMSS` and restores them if verification fails. It leaves `apps`, `repos`, and `data` untouched. After reviewing `apps/NAME.json`, `apps/NAME.env`, and any localhost port override, deploy with `& $M deploy -Name NAME`.

## Tailscale access

Sign in to Tailscale on the Windows host before deploying. After a Dockerfile or Compose Web service passes its health checks, MiniDeploy publishes it with Tailscale Serve and prints its tailnet URL. By default, the Serve URL uses HTTP on the app's localhost port. Devices still need access to this host and port under the tailnet's rules. Docker ports remain bound to localhost.

- In Dockerfile mode, `-Port` sets the localhost port. In Compose mode, MiniDeploy uses the selected service's single fixed TCP port bound to `127.0.0.1`. Set `-Port` when adding the app if the service publishes multiple local ports. Services without a published TCP port do not get a route.
- Use `-NoServe` for applications that should stay local. Use `-HttpsPort` with a tailnet that has HTTPS certificates enabled. Existing explicit `httpsPort` and `noServe` settings are honored.
- If Tailscale publication fails, the deploy command reports the error and keeps the healthy app running locally. MiniDeploy leaves conflicting Tailscale routes in place. `remove -Name NAME` stops the application and removes routes created by MiniDeploy.

`doctor` reports Windows memory, free disk space, Docker CPU/memory, Compose version, and WSL status where available. Builds save full stdout and stderr under `MiniDeploy/logs/NAME-build-*.log`. They classify resource exhaustion, pip errors, transient EOF/network errors, and other errors. Only transient network errors receive one retry using the existing cache. Build logs may contain secrets emitted by upstream steps; redact before sharing.

Compose builds finish before `up`. Deployment requires either a configured `healthPath` plus localhost `port`, or a Compose healthcheck on the selected service. Verify that an upstream healthcheck is meaningful; a command that always succeeds is not proof of health. `update` still only fetches and records a pending revision; it does not switch source or deploy.

Dockerfile deployments retain the last verified image tag and attempt to restore it after a failed deployment. `rollback -Name NAME` restores that image and verifies the configured HTTP health path. This does not roll back database state. Compose rollback is **not** implemented: builds fail before replacing containers, but a failure during `up` or health verification may require manual recovery. For stateful Compose services, take an application-consistent backup and verify recovery steps before updating.

This package passed Windows PowerShell 5.1 syntax and smoke tests in the authoring environment. Docker Desktop and application deployment require validation on the target Mini PC. Weekly automatic deployment remains disabled.

## GitHub releases

Push a version tag such as `v2.8.2` to run the Windows PowerShell 5.1 tests and publish a GitHub Release with `MiniDeploy-v2.8.2.zip`. Tags such as `v2.8.2-rc.1` publish as prereleases.

The installer ZIP is built from the tagged commit using a fixed list of installer scripts, documentation, and installer tests. The workflow checks those files for common credential patterns and verifies the uploaded ZIP before publishing the release.
