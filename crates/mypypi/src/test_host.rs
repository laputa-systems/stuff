use crate::models::Target;
use crate::platforms::{current_platform, python_binary};
use crate::process_policy::{run_capture, uv_environment};
use crate::sandbox::resolve_program;

const WITHOUT_PYTHON_TOOLS: &str = "MYPYPI_TEST_HOST_WITHOUT_PYTHON_TOOLS";

pub fn python_tools() -> Option<Target> {
    let path = std::env::var("PATH").unwrap_or_default();
    usable_or_excused(find_python_tools(&python_binary(), &path), WITHOUT_PYTHON_TOOLS, declared(WITHOUT_PYTHON_TOOLS))
}

pub fn declared(variable: &str) -> bool {
    std::env::var(variable).is_ok_and(|value| value == "1")
}

pub fn usable_or_excused<T>(needed: Result<T, String>, variable: &str, excused: bool) -> Option<T> {
    match needed {
        Ok(value) => Some(value),
        Err(reason) if excused => {
            eprintln!("skipping, because {variable}=1: {reason}");
            None
        }
        Err(reason) => panic!("{reason}"),
    }
}

pub fn host_target(python: &str) -> Result<Target, String> {
    let probe = "import sys; print(sys.implementation.name, sys.version_info.major, sys.version_info.minor)";
    let command = [python, "-I", "-c", probe].map(str::to_string);
    let output = run_capture(&command, None, &uv_environment(None), None, 10).map_err(|_| format!("{python} could not run"))?;
    let ["cpython", major, minor] = output.stdout.split_whitespace().collect::<Vec<_>>()[..] else {
        return Err(format!("{python} is not a CPython interpreter"));
    };
    let platform = current_platform().ok_or_else(|| format!("{python} is not built for a platform mypypi supports"))?;
    Target::new(&format!("{major}.{minor}"), &platform).map_err(|error| format!("{python}: {}", error.detail))
}

fn find_python_tools(python: &str, path: &str) -> Result<Target, String> {
    resolve_program("uv", path).ok_or("uv is not on PATH")?;
    host_target(python)
}

#[test]
fn a_host_without_the_python_tools_is_told_which_one_is_missing() {
    let empty = tempfile::tempdir().unwrap();
    assert_eq!(find_python_tools("python3", empty.path().to_str().unwrap()).unwrap_err(), "uv is not on PATH");
    assert_eq!(host_target("/nonexistent/python3").unwrap_err(), "/nonexistent/python3 could not run");
}

#[test]
#[should_panic(expected = "uv is not on PATH")]
fn a_missing_requirement_fails_the_test() {
    usable_or_excused::<()>(Err("uv is not on PATH".to_string()), "HOST_WITHOUT_UV", false);
}

#[test]
fn a_host_declared_without_a_requirement_skips_the_test() {
    assert!(usable_or_excused::<()>(Err("uv is not on PATH".to_string()), "HOST_WITHOUT_UV", true).is_none());
}
