//! Command output. A reader that stops early, as in `stuff ls | head`, is no failure: the rest of
//! the output is dropped and the command ends with its own exit code.

use std::fmt::Arguments;
use std::io::{ErrorKind, Write as _};

/// Write to stdout, and end the process with an error when it can't be written.
pub fn write(text: Arguments<'_>) {
    let mut stdout = std::io::stdout().lock();
    match stdout.write_fmt(text).and_then(|()| stdout.flush()) {
        Err(error) if error.kind() != ErrorKind::BrokenPipe => {
            eprintln!("stuff: could not write the output: {error}");
            std::process::exit(1);
        }
        _ => {}
    }
}

#[macro_export]
macro_rules! out {
    ($($text:tt)*) => { $crate::stdout::write(format_args!($($text)*)) };
}

#[macro_export]
macro_rules! outln {
    ($($text:tt)*) => { $crate::out!("{}\n", format_args!($($text)*)) };
}
