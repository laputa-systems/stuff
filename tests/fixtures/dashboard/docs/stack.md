# Stack

## Shape

| Layer | Contents | The slot it fills |
| --- | --- | --- |
| Host and install | `usr`, `mactop` | Homebrew + machine bootstrap |
| Programmable system | `xsh` | typed automation and host APIs |
| OS and userland | `laputa`, `mdevd-rs`, `doas-rs` | distro, init, device manager |
| Virtualization and browsers | `ctrs` | Docker Desktop |
| Toolchain and build | `forge`, `kache`, `ssh-build` | compiler backend, cache |
| Language runtimes | `python-build` | CPython |
| Distribution | `stuff`, `srv` | registries and static hosting |
| Applications | `img`, `lz` | the workloads that prove the stack |
| Research | `moonbase` | work that is not shown |
