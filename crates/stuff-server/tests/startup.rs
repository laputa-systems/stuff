use std::net::TcpListener;
use std::process::{Command, Output};

/// Runs the server with arguments that must keep it from starting.
fn refused(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_stuff-server")).args(args).output().expect("run stuff-server")
}

fn stderr(output: &Output) -> String {
    String::from_utf8(output.stderr.clone()).expect("UTF-8 diagnostics")
}

#[test]
fn a_route_that_is_missing_or_a_file_is_named() {
    let work = tempfile::tempdir().expect("scratch directory");
    let missing = work.path().join("site");
    let missing = missing.to_str().expect("UTF-8 path");
    let output = refused(&["--bind", "127.0.0.1:0", "--route", &format!("/={missing}")]);
    assert_eq!(output.status.code(), Some(1));
    assert!(stderr(&output).starts_with(&format!("stuff-server: could not serve {missing}: ")), "{}", stderr(&output));

    std::fs::write(missing, "not a site").expect("write a file");
    // An address in use ends the run even if the file were accepted.
    let taken = TcpListener::bind("127.0.0.1:0").expect("take a port");
    let address = taken.local_addr().expect("local address").to_string();
    let output = refused(&["--bind", &address, "--route", &format!("/={missing}")]);
    assert_eq!(stderr(&output), format!("stuff-server: could not serve {missing}: not a directory\n"));
}

#[test]
fn an_address_in_use_is_named() {
    let work = tempfile::tempdir().expect("scratch directory");
    let taken = TcpListener::bind("127.0.0.1:0").expect("take a port");
    let address = taken.local_addr().expect("local address").to_string();
    let output = refused(&["--bind", &address, "--route", &format!("/={}", work.path().display())]);
    assert_eq!(output.status.code(), Some(1));
    assert!(stderr(&output).starts_with(&format!("stuff-server: could not listen on {address}: ")), "{}", stderr(&output));
}

#[test]
fn help_is_not_an_error() {
    let output = refused(&["--help"]);
    assert_eq!(output.status.code(), Some(0));
    assert!(String::from_utf8_lossy(&output.stdout).starts_with("usage: stuff-server "));
}
