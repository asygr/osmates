// The listener behind `printer/next`: open while the host asks, and never longer (ADR-0293).
use std::io;
use std::net::{SocketAddr, TcpListener};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use super::Next;
use crate::protocol::RpcError;
use crate::tunnel::{self, Table};

// The host asks again well within it, also after a lost connection.
const GRACE: Duration = Duration::from_secs(30);

// The agent's own part of 127/8, as its DNS has, on IPP's port (RFC 8010 section 4).
#[cfg(windows)]
pub static DOOR: Door = Door::new(
    SocketAddr::V4(std::net::SocketAddrV4::new(
        std::net::Ipv4Addr::new(127, 79, 83, 53),
        631,
    )),
    GRACE,
);

pub struct Door {
    address: SocketAddr,
    grace: Duration,
    state: Mutex<State>,
}

struct State {
    listener: Option<Arc<TcpListener>>,
    asked: Option<Instant>,
    // The request that waits now; a newer one takes its place, as the host's connection it came on is gone.
    turn: u64,
    waiting: Option<Arc<tunnel::Waker>>,
}

impl Door {
    const fn new(address: SocketAddr, grace: Duration) -> Door {
        Door {
            address,
            grace,
            state: Mutex::new(State {
                listener: None,
                asked: None,
                turn: 0,
                waiting: None,
            }),
        }
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state
            .lock()
            .expect("the printer's lock is never poisoned")
    }

    pub fn next(
        &'static self,
        tunnels: &'static Table,
        id: &str,
        wait: Duration,
    ) -> Result<Next, RpcError> {
        let deadline = Instant::now() + wait;
        let waker = tunnel::Waker::new()
            .map(Arc::new)
            .map_err(|error| RpcError::system("cannot wait for a connection", &error))?;
        let turn = {
            let mut state = self.lock();
            state.turn += 1;
            if let Some(older) = state.waiting.replace(Arc::clone(&waker)) {
                older.wake();
            }
            state.turn
        };
        loop {
            let listener = {
                let mut state = self.lock();
                if tunnels.holds(id) {
                    return Ok(Next { accepted: true });
                }
                if state.turn != turn {
                    return Ok(Next { accepted: false });
                }
                let listener = self.listening(&mut state)?;
                match listener.accept() {
                    Ok((stream, _)) => {
                        tunnels.adopt(id, stream)?;
                        return Ok(Next { accepted: true });
                    }
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => {}
                    // The program that connected is gone again.
                    Err(error)
                        if matches!(
                            error.kind(),
                            io::ErrorKind::Interrupted
                                | io::ErrorKind::ConnectionAborted
                                | io::ErrorKind::ConnectionReset
                        ) =>
                    {
                        continue;
                    }
                    Err(error) => {
                        state.listener = None;
                        return Err(RpcError::system("cannot take a connection", &error));
                    }
                }
                listener
            };
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Ok(Next { accepted: false });
            }
            tunnel::wait_for_connection(&listener, &waker, left)
                .map_err(|error| RpcError::system("cannot wait for a connection", &error))?;
        }
    }

    fn listening(&'static self, state: &mut State) -> Result<Arc<TcpListener>, RpcError> {
        state.asked = Some(Instant::now());
        if let Some(listener) = &state.listener {
            return Ok(Arc::clone(listener));
        }
        let listener = TcpListener::bind(self.address)
            .and_then(|listener| {
                listener.set_nonblocking(true)?;
                Ok(Arc::new(listener))
            })
            .map_err(|error| {
                RpcError::system(&format!("cannot listen on {}", self.address), &error)
            })?;
        state.listener = Some(Arc::clone(&listener));
        thread::spawn(move || self.close_unasked());
        Ok(listener)
    }

    // Without a host that asks, Windows finds the printer offline instead of a connection nothing answers.
    fn close_unasked(&self) {
        loop {
            let left = {
                let mut state = self.lock();
                let quiet = state.asked.map_or(self.grace, |asked| asked.elapsed());
                if quiet >= self.grace {
                    state.listener = None;
                    return;
                }
                self.grace - quiet
            };
            thread::sleep(left);
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpStream;

    fn table() -> &'static Table {
        Box::leak(Box::new(Table::new()))
    }

    fn door(grace: Duration) -> &'static Door {
        // A port of the system's choice, let go for the door to take.
        let address = TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap();
        Box::leak(Box::new(Door::new(address, grace)))
    }

    const FIRST: &str = "e000000000000001";
    const SECOND: &str = "e000000000000002";

    fn read(table: &Table, id: &str) -> Vec<u8> {
        table
            .read(
                serde_json::from_value(serde_json::json!({
                    "tunnel": id, "offset": 0, "max": 1024, "waitMs": 5000,
                }))
                .unwrap(),
            )
            .unwrap()
            .1
    }

    #[test]
    fn a_connection_becomes_the_tunnel_the_host_named() {
        let (table, door) = (table(), door(GRACE));
        assert_eq!(
            door.next(table, FIRST, Duration::ZERO).unwrap(),
            Next { accepted: false }
        );
        let mut client = TcpStream::connect(door.address).unwrap();
        client.write_all(b"POST").unwrap();
        let next = door.next(table, FIRST, Duration::from_secs(5)).unwrap();
        assert!(next.accepted);
        assert_eq!(read(table, FIRST), b"POST");
        table
            .send(
                serde_json::from_value(serde_json::json!({
                    "tunnel": FIRST, "offset": 0, "close": true,
                }))
                .unwrap(),
                b"HTTP",
            )
            .unwrap();
        let mut answer = Vec::new();
        client.read_to_end(&mut answer).unwrap();
        assert_eq!(answer, b"HTTP");
    }

    // The host asks again when the first answer got lost with its connection.
    #[test]
    fn asking_again_answers_for_the_connection_that_has_the_id() {
        let (table, door) = (table(), door(GRACE));
        door.next(table, FIRST, Duration::ZERO).unwrap();
        let _client = TcpStream::connect(door.address).unwrap();
        let _other = TcpStream::connect(door.address).unwrap();
        for _ in 0..2 {
            assert!(
                door.next(table, FIRST, Duration::from_secs(5))
                    .unwrap()
                    .accepted
            );
        }
        assert!(
            door.next(table, SECOND, Duration::from_secs(5))
                .unwrap()
                .accepted
        );
        assert_eq!(
            door.next(table, "e000000000000003", Duration::ZERO)
                .unwrap(),
            Next { accepted: false }
        );
    }

    #[test]
    fn a_newer_request_ends_the_one_that_waits() {
        let (table, door) = (table(), door(GRACE));
        let older = thread::spawn(move || door.next(table, FIRST, Duration::from_secs(10)));
        let deadline = Instant::now() + Duration::from_secs(5);
        while door.lock().listener.is_none() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(5));
        }
        let started = Instant::now();
        assert_eq!(
            door.next(table, SECOND, Duration::ZERO).unwrap(),
            Next { accepted: false }
        );
        assert_eq!(older.join().unwrap().unwrap(), Next { accepted: false });
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn closes_once_no_host_asks_and_opens_again() {
        let (table, door) = (table(), door(Duration::from_millis(100)));
        door.next(table, FIRST, Duration::ZERO).unwrap();
        assert!(TcpStream::connect(door.address).is_ok());
        let deadline = Instant::now() + Duration::from_secs(5);
        while door.lock().listener.is_some() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        assert!(door.lock().listener.is_none());
        // A program another test forks holds a copy of the listener until its exec.
        while TcpStream::connect(door.address).is_ok() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        assert!(TcpStream::connect(door.address).is_err());
        door.next(table, FIRST, Duration::ZERO).unwrap();
        assert!(TcpStream::connect(door.address).is_ok());
    }

    #[test]
    fn a_taken_port_says_so() {
        let holder = TcpListener::bind("127.0.0.1:0").unwrap();
        let door: &'static Door =
            Box::leak(Box::new(Door::new(holder.local_addr().unwrap(), GRACE)));
        let error = door.next(table(), FIRST, Duration::ZERO).unwrap_err();
        assert_eq!(error.code, RpcError::SYSTEM_ERROR);
        assert!(
            error.message.starts_with("cannot listen on 127.0.0.1:"),
            "{}",
            error.message
        );
    }
}
