use std::io::{self, Read, Write};
use std::process::ExitCode;

fn main() -> ExitCode {
    let mut input = Vec::new();
    let result = io::stdin()
        .read_to_end(&mut input)
        .and_then(|_| owned_tools_smoke::compress(&input, 3))
        .and_then(|frame| io::stdout().write_all(&frame));
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("owned-tools-smoke: {error}");
            ExitCode::FAILURE
        }
    }
}
