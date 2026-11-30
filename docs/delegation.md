# Delegation

Historical: host selection now delegates to iac; the application keeps build, activation and rollback.

`make worker-deploy` and `make deploy` resolve `iac` through `IAC_ROOT` or `PATH` and require the `stuff` scope before running `deploy/native/deploy-worker.sh`. The worker build, release staging and native activation stay in this repository.
