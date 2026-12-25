#![forbid(unsafe_code)]

use std::io::{Error, ErrorKind, Read, Result};
use std::net::TcpStream;
use std::time::{Duration, Instant};

/// How slowly a client may send a request body: no gap longer than `idle`, and
/// never behind `bytes_per_sec` by more than `allowance`.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Pace {
    pub idle: Duration,
    pub allowance: Duration,
    pub bytes_per_sec: u64,
}

impl Pace {
    /// Five parallel layers, Docker's default, still fit through a 1 Mbit/s uplink at this rate.
    pub const fn with_idle(idle: Duration) -> Self {
        Self { idle, allowance: Duration::from_secs(60), bytes_per_sec: 16 * 1024 }
    }

    fn deadline(self, received: u64) -> Duration {
        self.allowance.saturating_add(Duration::from_secs_f64(received as f64 / self.bytes_per_sec as f64))
    }
}

/// Reads a body of at most `limit` bytes. Framing earns no time beyond `limit`,
/// so the whole read ends within `allowance + limit / bytes_per_sec`.
pub(crate) struct PacedBody<'a> {
    stream: &'a mut TcpStream,
    pace: Pace,
    limit: u64,
    received: u64,
    started: Instant,
}

impl<'a> PacedBody<'a> {
    pub fn new(stream: &'a mut TcpStream, pace: Pace, limit: u64) -> Self {
        Self { stream, pace, limit, received: 0, started: Instant::now() }
    }
}

impl Read for PacedBody<'_> {
    fn read(&mut self, buffer: &mut [u8]) -> Result<usize> {
        let too_slow = || Error::new(ErrorKind::TimedOut, "the request body arrived too slowly");
        let left = self.pace.deadline(self.received).saturating_sub(self.started.elapsed());
        if left.is_zero() {
            return Err(too_slow());
        }
        self.stream.set_read_timeout(Some(left.min(self.pace.idle)))?;
        let read = self.stream.read(buffer).map_err(|error| match error.kind() {
            ErrorKind::WouldBlock | ErrorKind::TimedOut => too_slow(),
            _ => error,
        })?;
        self.received = self.received.saturating_add(read as u64).min(self.limit);
        Ok(read)
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::Write;
    use std::net::TcpListener;

    pub(crate) const QUICK: Pace = Pace { idle: Duration::from_millis(400), allowance: Duration::from_millis(500), bytes_per_sec: 1000 };

    pub(crate) fn receive<T>(send: impl FnOnce(TcpStream) + Send + 'static, read: impl FnOnce(&mut TcpStream) -> T) -> (T, Duration) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (mut server, _) = listener.accept().unwrap();
        let sender = std::thread::spawn(move || send(client));
        let started = Instant::now();
        let outcome = read(&mut server);
        let elapsed = started.elapsed();
        drop(server);
        sender.join().unwrap();
        (outcome, elapsed)
    }

    fn read_from(pace: Pace, limit: u64, send: impl FnOnce(TcpStream) + Send + 'static) -> (Result<usize>, Duration) {
        receive(send, |server| PacedBody::new(server, pace, limit).read_to_end(&mut Vec::new()))
    }

    pub(crate) fn trickle(bytes: usize, gap: Duration) -> impl FnOnce(TcpStream) + Send + 'static {
        move |mut client| {
            while client.write_all(&vec![b'a'; bytes]).is_ok() {
                std::thread::sleep(gap);
            }
        }
    }

    #[test]
    fn a_sender_that_never_goes_idle_is_still_cut_off_when_it_is_too_slow() {
        let (outcome, elapsed) = read_from(QUICK, 1 << 30, trickle(1, Duration::from_millis(20)));
        assert_eq!(outcome.unwrap_err().kind(), ErrorKind::TimedOut);
        assert!(elapsed >= Duration::from_millis(450) && elapsed < Duration::from_secs(5), "{elapsed:?}");
    }

    #[test]
    fn bytes_past_the_limit_earn_no_more_time() {
        let (outcome, elapsed) = read_from(QUICK, 100, trickle(1000, Duration::from_millis(20)));
        assert_eq!(outcome.unwrap_err().kind(), ErrorKind::TimedOut);
        assert!(elapsed >= Duration::from_millis(550) && elapsed < Duration::from_secs(5), "{elapsed:?}");
    }

    #[test]
    fn a_slow_body_above_the_minimum_rate_outlasts_the_allowance() {
        let pace = Pace { idle: Duration::from_secs(10), allowance: Duration::from_secs(2), bytes_per_sec: 1000 };
        let (outcome, elapsed) = read_from(pace, 1 << 30, |mut client| {
            for _ in 0..25 {
                client.write_all(&[b'a'; 1000]).unwrap();
                std::thread::sleep(Duration::from_millis(100));
            }
        });
        assert_eq!(outcome.unwrap(), 25_000);
        assert!(elapsed > pace.allowance, "{elapsed:?}");
    }

    #[test]
    fn an_idle_sender_is_cut_off_before_its_allowance_ends() {
        let pace = Pace { allowance: Duration::from_secs(60), ..QUICK };
        let (outcome, elapsed) = read_from(pace, 1 << 30, |mut client| {
            client.write_all(b"a").unwrap();
            let _ = client.read(&mut [0]);
        });
        assert_eq!(outcome.unwrap_err().kind(), ErrorKind::TimedOut);
        assert!(elapsed < Duration::from_secs(10), "{elapsed:?}");
    }

    #[test]
    fn the_largest_upload_at_the_minimum_rate_meets_its_deadline() {
        let pace = Pace::with_idle(Duration::from_secs(60));
        let size = 20 * 1024 * 1024 * 1024;
        assert_eq!(pace.deadline(0), Duration::from_secs(60));
        assert_eq!(pace.deadline(size), Duration::from_secs(60 + size / (16 * 1024)));
    }
}
