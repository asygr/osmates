// `printer/next` (ADR-0293): while the host asks, the agent listens on an address of the guest's own loopback, where
// Windows has the Mac's printer, and each connection becomes a tunnel of ADR-0084 under the id the host named.
#[cfg(any(windows, test))]
mod door;

use serde::{Deserialize, Serialize};

use crate::protocol::RpcError;
use crate::tunnel;

const MAX_WAIT_MS: u64 = 10_000;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct NextParams {
    // The tunnel the next connection becomes. Asked for again, it answers for the connection that has it.
    pub tunnel: String,
    pub wait_ms: u64,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct Next {
    pub accepted: bool,
}

pub fn next(params: NextParams) -> Result<Next, RpcError> {
    if !tunnel::is_tunnel_id(&params.tunnel) {
        return Err(RpcError::invalid_params(
            "tunnel must be 16 lowercase hexadecimal digits",
        ));
    }
    if params.wait_ms > MAX_WAIT_MS {
        return Err(RpcError::invalid_params(format!(
            "waitMs must be at most {MAX_WAIT_MS}"
        )));
    }
    #[cfg(windows)]
    return door::DOOR.next(
        &tunnel::TUNNELS,
        &params.tunnel,
        std::time::Duration::from_millis(params.wait_ms),
    );
    #[cfg(not(windows))]
    Err(RpcError::new(
        RpcError::UNAVAILABLE,
        "only a Windows guest prints to the Mac's printers",
    ))
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    const TUNNEL: &str = "e000000000000001";

    #[test]
    fn checks_its_params_and_serves_windows_alone() {
        for params in [
            serde_json::json!({ "tunnel": "printer", "waitMs": 0 }),
            serde_json::json!({ "tunnel": TUNNEL, "waitMs": 10_001 }),
        ] {
            let error = next(serde_json::from_value(params).unwrap()).unwrap_err();
            assert_eq!(error.code, RpcError::INVALID_PARAMS);
        }
        let error = next(NextParams {
            tunnel: TUNNEL.to_string(),
            wait_ms: 0,
        })
        .unwrap_err();
        assert_eq!(error.code, RpcError::UNAVAILABLE);
    }
}
