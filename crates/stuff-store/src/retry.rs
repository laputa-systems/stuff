//! Repeats a download that failed for a moment: a connection that dropped, or a server that is busy.

use std::fmt::Display;
use std::time::Duration;

pub const ATTEMPTS: u32 = 4;
const FIRST_DELAY: Duration = Duration::from_secs(2);

pub enum Failure<E> {
    Transient(E),
    Permanent(E),
}

/// Runs `attempt` until it succeeds, fails permanently, or has failed `ATTEMPTS` times. `pause` gets the
/// failure and the wait before the next attempt, which doubles each time.
pub fn with_retries<T, E>(
    mut attempt: impl FnMut() -> Result<T, Failure<E>>,
    pause: impl Fn(&E, Duration),
) -> Result<T, E> {
    let mut delay = FIRST_DELAY;
    for remaining in (0..ATTEMPTS).rev() {
        match attempt() {
            Ok(value) => return Ok(value),
            Err(Failure::Permanent(error)) => return Err(error),
            Err(Failure::Transient(error)) if remaining == 0 => return Err(error),
            Err(Failure::Transient(error)) => {
                pause(&error, delay);
                delay *= 2;
            }
        }
    }
    unreachable!("ATTEMPTS is non-zero")
}

/// The usual `pause`: says on stderr what failed, then sleeps.
pub fn announce_and_sleep(error: &impl Display, delay: Duration) {
    eprintln!("{error}; trying again in {} seconds", delay.as_secs());
    std::thread::sleep(delay);
}

pub fn is_transient_status(status: u16) -> bool {
    matches!(status, 408 | 429) || status >= 500
}

#[cfg(test)]
mod tests {
    use super::{with_retries, Failure, ATTEMPTS};
    use std::cell::{Cell, RefCell};

    #[test]
    fn transient_failures_are_retried_with_doubling_pauses_until_success() {
        let calls = Cell::new(0);
        let pauses = RefCell::new(Vec::new());
        let result = with_retries(
            || {
                calls.set(calls.get() + 1);
                if calls.get() < 3 { Err(Failure::Transient("reset")) } else { Ok(7) }
            },
            |error, delay| pauses.borrow_mut().push((*error, delay.as_secs())),
        );
        assert_eq!(result.unwrap(), 7);
        assert_eq!(*pauses.borrow(), [("reset", 2), ("reset", 4)]);
    }

    #[test]
    fn a_permanent_failure_is_not_retried_and_transient_ones_give_up() {
        let calls = Cell::new(0);
        let fail = |failure: fn(&'static str) -> Failure<&'static str>| {
            calls.set(0);
            with_retries::<(), _>(
                || {
                    calls.set(calls.get() + 1);
                    Err(failure("no"))
                },
                |_, _| {},
            )
        };
        assert_eq!(fail(Failure::Permanent), Err("no"));
        assert_eq!(calls.get(), 1);
        assert_eq!(fail(Failure::Transient), Err("no"));
        assert_eq!(calls.get(), ATTEMPTS);
    }
}
