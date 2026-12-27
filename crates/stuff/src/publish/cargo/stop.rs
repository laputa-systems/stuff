use std::io::Read;
use std::os::unix::process::CommandExt;
use std::process::{Command, Output};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use rustix::process::{Pid, Signal, kill_process_group};

use crate::publish::PublishError;
use crate::publish::interrupt::Hold;

const POLL: Duration = Duration::from_millis(20);

/// Set while a [`Stop`] exists, and for good once one has reported a signal. The publish then ends by
/// itself, so nothing else may end the process.
static ENDS_ITSELF: AtomicUsize = AtomicUsize::new(0);

/// Whether the publish deals with a signal itself.
pub(crate) fn ends_itself() -> bool {
    ENDS_ITSELF.load(Ordering::SeqCst) != 0
}

/// Holds back the first signal while Cargo runs. Cargo has then rewritten the workspace's `Cargo.lock`
/// for the loopback index, and the publication puts it back before it ends.
pub(super) struct Stop(Hold);

impl Stop {
    pub(super) fn install() -> Result<Self, PublishError> {
        let hold = Hold::new()?;
        ENDS_ITSELF.fetch_add(1, Ordering::SeqCst);
        Ok(Self(hold))
    }

    /// Runs `command`, whose output is piped, and ends it, with everything it started, when a signal arrives.
    pub(super) fn output(&self, command: &mut Command) -> Result<Output, PublishError> {
        let failed = |error: std::io::Error| PublishError::Usage(format!("could not run cargo publish: {error}"));
        self.check()?;
        let mut child = command.process_group(0).spawn().map_err(failed)?;
        let stdout = read_all(child.stdout.take());
        let stderr = read_all(child.stderr.take());
        let status = loop {
            if let Some(status) = child.try_wait().map_err(failed)? {
                break status;
            }
            if self.check().is_err() {
                // Cargo's own children, a build script for one, would otherwise go on without it.
                let _ = kill_process_group(Pid::from_child(&child), Signal::TERM);
                break child.wait().map_err(failed)?;
            }
            std::thread::sleep(POLL);
        };
        self.check()?;
        Ok(Output { status, stdout: stdout.join().unwrap_or_default(), stderr: stderr.join().unwrap_or_default() })
    }

    /// Reports the signal that arrived. One that comes later is no longer this one's to deal with.
    pub(super) fn finish(self) -> Result<(), PublishError> {
        let result = self.check();
        if result.is_err() {
            ENDS_ITSELF.fetch_add(1, Ordering::SeqCst);
        }
        result
    }

    fn check(&self) -> Result<(), PublishError> {
        self.0.received().map_or(Ok(()), |signal| Err(PublishError::Interrupted(signal)))
    }
}

impl Drop for Stop {
    fn drop(&mut self) {
        ENDS_ITSELF.fetch_sub(1, Ordering::SeqCst);
    }
}

fn read_all<R: Read + Send + 'static>(pipe: Option<R>) -> std::thread::JoinHandle<Vec<u8>> {
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(mut pipe) = pipe {
            let _ = pipe.read_to_end(&mut bytes);
        }
        bytes
    })
}
