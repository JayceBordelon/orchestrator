mod activation;
mod control;
mod health;
mod message_policy;
mod registry;
mod supervisor;
mod writer;

pub(crate) use crate::remote::endpoint::*;
pub(crate) use activation::*;
pub(crate) use control::*;
pub(crate) use message_policy::*;
pub(crate) use registry::*;
pub(crate) use supervisor::*;
pub(crate) use writer::NativeEndpointTransport;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ClientEndpointStatus {
    Connecting,
    Online,
    Reconnecting,
    Attention,
    Disabled,
}
