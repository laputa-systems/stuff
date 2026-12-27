//! Repeats a download that failed for a moment: a connection that dropped, or a server that is busy.

use std::fmt::Display;
use std::time::Duration;

pub const ATTEMPTS: u32 = 4;
const FIRST_DELAY: Duration = Duration::from_secs(2);
/// A server that asks for a longer wait than this is not waited for.
pub const LONGEST_ASKED_DELAY: Duration = Duration::from_secs(300);

pub enum Failure<E> {
    Transient(E),
    /// The server is busy and asks to be left alone for this long.
    Busy(E, Duration),
    Permanent(E),
}

impl<E> Failure<E> {
    /// The failure that an HTTP answer other than the expected one stands for.
    pub fn of_status(error: E, status: u16, retry_after: Option<&str>) -> Self {
        if !is_transient_status(status) {
            return Failure::Permanent(error);
        }
        match retry_after.and_then(asked_delay) {
            Some(delay) => Failure::Busy(error, delay),
            None => Failure::Transient(error),
        }
    }
}

/// The seconds of a `Retry-After` header. Its other form, a date, counts as none.
pub fn asked_delay(retry_after: &str) -> Option<Duration> {
    retry_after.trim().parse().ok().map(Duration::from_secs)
}

/// Runs `attempt` until it succeeds, fails permanently, or has failed `ATTEMPTS` times. `pause` gets the
/// failure and the wait before the next attempt, which doubles each time and is never shorter than the server asked.
pub fn with_retries<T, E>(
    mut attempt: impl FnMut() -> Result<T, Failure<E>>,
    pause: impl Fn(&E, Duration),
) -> Result<T, E> {
    let mut delay = FIRST_DELAY;
    for remaining in (0..ATTEMPTS).rev() {
        match attempt() {
            Ok(value) => return Ok(value),
            Err(Failure::Permanent(error)) => return Err(error),
            Err(Failure::Transient(error) | Failure::Busy(error, _)) if remaining == 0 => return Err(error),
            Err(Failure::Busy(error, asked)) if asked > LONGEST_ASKED_DELAY => return Err(error),
            Err(Failure::Busy(error, asked)) => {
                pause(&error, delay.max(asked));
                delay *= 2;
            }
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
    use std::time::Duration;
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
    fn a_busy_server_gets_the_wait_it_asks_for_within_a_limit() {
        let run = |retry_after: &str| {
            let pauses = RefCell::new(Vec::new());
            let answer = with_retries::<(), _>(
                || Err(Failure::of_status("busy", 429, Some(retry_after))),
                |_, delay: Duration| pauses.borrow_mut().push(delay.as_secs()),
            );
            assert_eq!(answer, Err("busy"));
            pauses.into_inner()
        };
        assert_eq!(run("5"), [5, 5, 8]);
        assert_eq!(run("300"), [300, 300, 300]);
        assert!(run("301").is_empty());
        assert_eq!(run("Sun, 27 Dec 2026 12:00:00 GMT"), [2, 4, 8]);
        assert!(matches!(Failure::of_status("gone", 404, Some("5")), Failure::Permanent("gone")));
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
