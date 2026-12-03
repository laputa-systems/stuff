#![forbid(unsafe_code)]

use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

struct Process(Child);

impl Drop for Process {
    fn drop(&mut self) {
        let group = format!("-{}", self.0.id());
        let _ = Command::new("/bin/kill").args(["-s", "KILL", "--", &group]).status();
        let _ = self.0.wait();
    }
}

fn alive(pid: u32) -> bool {
    #[cfg(target_os = "linux")]
    if let Ok(stat) = std::fs::read_to_string(format!("/proc/{pid}/stat")) {
        if stat.rsplit_once(") ").is_some_and(|(_, rest)| rest.starts_with('Z')) {
            return false;
        }
    }
    Command::new("/bin/kill").args(["-0", &pid.to_string()])
        .stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|status| status.success())
}

fn wait_for_pid(path: &Path) -> u32 {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        if let Ok(text) = std::fs::read_to_string(path) {
            if let Ok(pid) = text.trim().parse() { return pid; }
        }
        assert!(Instant::now() < deadline, "probe did not start");
        thread::sleep(Duration::from_millis(10));
    }
}

fn check_signal(signal: &str, expected: i32, group: bool) {
    let dir = tempfile::tempdir().unwrap();
    let bin = dir.path().join("bin");
    std::fs::create_dir(&bin).unwrap();
    let cargo = bin.join("cargo");
    let pid_file = dir.path().join("probe.pid");
    let descendant_file = dir.path().join("descendant.pid");
    std::fs::write(&cargo, format!(
        "#!/bin/sh\nprintf '%s' \"$$\" > '{}'\n/bin/sleep 30 &\nprintf '%s' \"$!\" > '{}'\nwait\n",
        pid_file.display(), descendant_file.display(),
    )).unwrap();
    std::fs::set_permissions(&cargo, std::fs::Permissions::from_mode(0o700)).unwrap();
    let path = format!("{}:/usr/bin:/bin", bin.display());
    let child = Command::new(env!("CARGO_BIN_EXE_stuff"))
        .args(["preflight", "publish-cargo", "--json"])
        .env_clear().env("PATH", path).env("STUFF_CONFIG_HOME", dir.path())
        .stdout(Stdio::null()).stderr(Stdio::null()).process_group(0).spawn().unwrap();
    let mut child = Process(child);
    let probe = wait_for_pid(&pid_file);
    let descendant = wait_for_pid(&descendant_file);
    let target = if group { format!("-{}", child.0.id()) } else { child.0.id().to_string() };
    assert!(Command::new("/bin/kill").args(["-s", signal, "--", &target]).status().unwrap().success());
    let status = child.0.wait().unwrap();
    assert_eq!(status.signal(), Some(expected));
    let deadline = Instant::now() + Duration::from_secs(10);
    while (alive(probe) || alive(descendant)) && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(10));
    }
    assert!(!alive(probe), "probe outlived interrupted preflight");
    assert!(!alive(descendant), "probe descendant outlived interrupted preflight");
}

#[test]
fn preflight_stops_probe_on_interrupt_and_outer_group_kill() {
    check_signal("INT", 2, false);
    check_signal("TERM", 15, false);
    check_signal("KILL", 9, true);
}

fn check_probe_completion(waits: bool) {
    let dir = tempfile::tempdir().unwrap();
    let bin = dir.path().join("bin");
    std::fs::create_dir(&bin).unwrap();
    let cargo = bin.join("cargo");
    let descendant_file = dir.path().join("descendant.pid");
    let suffix = if waits { "wait" } else { "exit 0" };
    std::fs::write(&cargo, format!(
        "#!/bin/sh\n/bin/sleep 30 &\nprintf '%s' \"$!\" > '{}'\n{suffix}\n",
        descendant_file.display(),
    )).unwrap();
    std::fs::set_permissions(&cargo, std::fs::Permissions::from_mode(0o700)).unwrap();
    let path = format!("{}:/usr/bin:/bin", bin.display());
    let child = Command::new(env!("CARGO_BIN_EXE_stuff"))
        .args(["preflight", "publish-cargo", "--json"])
        .env_clear().env("PATH", path).env("STUFF_CONFIG_HOME", dir.path())
        .stdout(Stdio::null()).stderr(Stdio::null()).process_group(0).spawn().unwrap();
    let mut child = Process(child);
    let descendant = wait_for_pid(&descendant_file);
    let _ = child.0.wait().unwrap();
    let deadline = Instant::now() + Duration::from_secs(10);
    while alive(descendant) && Instant::now() < deadline { thread::sleep(Duration::from_millis(10)); }
    assert!(!alive(descendant), "probe descendant outlived completed preflight");
}

#[test]
fn probe_descendants_stop_after_success_and_timeout() {
    check_probe_completion(false);
    check_probe_completion(true);
}
