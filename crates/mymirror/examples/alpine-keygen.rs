#![forbid(unsafe_code)]

use std::io::Write as _;
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::PathBuf;
use std::process::ExitCode;

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let [private_path, public_dir] = arguments.as_slice() else {
        eprintln!("usage: alpine-keygen PRIVATE_KEY_FILE PUBLIC_KEY_DIR");
        return ExitCode::from(2);
    };
    let generated = match mymirror::alpine::generate_signing_key() {
        Ok(generated) => generated,
        Err(error) => {
            eprintln!("alpine-keygen: {error}");
            return ExitCode::FAILURE;
        }
    };
    let private = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(private_path)
        .and_then(|mut file| file.write_all(generated.private_pem.as_bytes()));
    if let Err(error) = private {
        eprintln!("alpine-keygen: cannot create {private_path}: {error}");
        return ExitCode::FAILURE;
    }
    let public_path = PathBuf::from(public_dir).join(generated.public.name());
    if let Err(error) = std::fs::write(&public_path, generated.public.pem()) {
        eprintln!("alpine-keygen: cannot write {}: {error}", public_path.display());
        return ExitCode::FAILURE;
    }
    println!("{}", public_path.display());
    ExitCode::SUCCESS
}
