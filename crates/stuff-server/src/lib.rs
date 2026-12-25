#![forbid(unsafe_code)]

pub mod admission;
pub mod config;
pub mod serve;

pub use config::{Config, Route};
pub use serve::{map_request, open_verified, respond, FileResponse, Mapped, ResponseBody};
