use std::io::Write;
use std::process::{Command, Stdio};

#[test]
fn the_binary_compresses_stdin() {
    let input = b"the owned toolchain built this binary\n".repeat(64);
    let mut child = Command::new(env!("CARGO_BIN_EXE_owned-tools-smoke"))
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("the smoke binary starts");
    child
        .stdin
        .take()
        .expect("stdin is piped")
        .write_all(&input)
        .expect("the smoke binary reads stdin");
    let output = child.wait_with_output().expect("the smoke binary runs");
    assert!(output.status.success(), "the smoke binary exited with {}", output.status);
    let restored = owned_tools_smoke::decompress(&output.stdout).expect("stdout is a zstd frame");
    assert_eq!(restored, input);
}
