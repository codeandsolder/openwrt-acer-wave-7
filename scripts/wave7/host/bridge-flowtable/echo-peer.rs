// SPDX-License-Identifier: GPL-2.0-only
// Serialized, verified bidirectional traffic without external dependencies.
use std::{
    env, fs,
    io::{self, Read, Write},
    net::{SocketAddr, TcpListener, TcpStream, UdpSocket},
    path::Path,
    thread,
    time::{Duration, Instant},
};

const SIZE: usize = 512;
const PHASE: u32 = 64;
const CLIENT_TIMEOUT: Duration = Duration::from_secs(3);
const SERVER_TIMEOUT: Duration = Duration::from_secs(30);

fn payload(seq: u32) -> [u8; SIZE] {
    let mut bytes = [0; SIZE];
    bytes[..4].copy_from_slice(&seq.to_le_bytes());
    for (i, b) in bytes.iter_mut().enumerate().skip(4) {
        *b = (seq.wrapping_mul(19).wrapping_add(i as u32 * 73)) as u8;
    }
    bytes
}

fn valid(actual: &[u8], seq: u32) -> io::Result<()> {
    if actual != payload(seq) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "payload mismatch",
        ));
    }
    Ok(())
}

fn wait_gate(gate: &Path) -> io::Result<()> {
    fs::write(gate.join("phase"), b"64 verified echoes\n")?;
    let start = Instant::now();
    while !gate.join("continue").is_file() {
        if start.elapsed() > SERVER_TIMEOUT {
            return Err(io::Error::new(io::ErrorKind::TimedOut, "phase gate"));
        }
        thread::sleep(Duration::from_millis(10));
    }
    Ok(())
}

fn tcp_options(sock: &TcpStream, timeout: Duration) -> io::Result<()> {
    sock.set_nodelay(true)?;
    sock.set_read_timeout(Some(timeout))?;
    sock.set_write_timeout(Some(timeout))
}

fn udp_options(sock: &UdpSocket, timeout: Duration) -> io::Result<()> {
    sock.set_read_timeout(Some(timeout))?;
    sock.set_write_timeout(Some(timeout))
}

fn server(transport: &str, address: SocketAddr, gate: &Path) -> io::Result<()> {
    let mut buf = [0; SIZE + 1];
    match transport {
        "tcp" => {
            let listener = TcpListener::bind(address)?;
            fs::write(gate.join("ready"), b"ready\n")?;
            let (mut sock, _) = listener.accept()?;
            tcp_options(&sock, SERVER_TIMEOUT)?;
            for seq in 0..2 * PHASE {
                sock.read_exact(&mut buf[..SIZE])?;
                valid(&buf[..SIZE], seq)?;
                sock.write_all(&buf[..SIZE])?;
            }
        }
        "udp" => {
            let sock = UdpSocket::bind(address)?;
            udp_options(&sock, SERVER_TIMEOUT)?;
            fs::write(gate.join("ready"), b"ready\n")?;
            for seq in 0..2 * PHASE {
                let (size, peer) = sock.recv_from(&mut buf)?;
                valid(&buf[..size], seq)?;
                if sock.send_to(&buf[..size], peer)? != SIZE {
                    return Err(io::Error::other("short UDP send"));
                }
            }
        }
        _ => return Err(io::Error::other("unsupported transport")),
    }
    println!("SERVER_COMPLETE");
    Ok(())
}

fn client(
    gate: &Path,
    expect_blocked: bool,
    mut exchange: impl FnMut(u32) -> io::Result<()>,
) -> io::Result<()> {
    for seq in 0..PHASE {
        exchange(seq)?;
    }
    println!("PEER_PRE_PHASE_PASS");
    wait_gate(gate)?;
    for seq in PHASE..2 * PHASE {
        match exchange(seq) {
            Err(e)
                if expect_blocked
                    && seq == PHASE
                    && matches!(
                        e.kind(),
                        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
                    ) =>
            {
                println!("PEER_BLOCK_PASS");
                return Ok(());
            }
            Ok(()) if expect_blocked => {
                return Err(io::Error::other("blocked flow still delivered data"));
            }
            result => result?,
        }
    }
    println!("PEER_COMPLETE");
    Ok(())
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = env::args().skip(1).collect();
    let [role, transport, address, gate] = args.as_slice() else {
        return Err("usage: echo-peer server|client|client-block tcp|udp SOCKET GATE".into());
    };
    let address = address.parse()?;
    let gate = Path::new(gate);
    if role == "server" {
        return Ok(server(transport, address, gate)?);
    }
    if role != "client" && role != "client-block" {
        return Err("invalid peer role".into());
    }
    let expect_blocked = role == "client-block";
    let mut buf = [0; SIZE + 1];
    match transport.as_str() {
        "tcp" => {
            let mut sock = TcpStream::connect_timeout(&address, CLIENT_TIMEOUT)?;
            tcp_options(&sock, CLIENT_TIMEOUT)?;
            client(gate, expect_blocked, |seq| {
                sock.write_all(&payload(seq))?;
                sock.read_exact(&mut buf[..SIZE])?;
                valid(&buf[..SIZE], seq)
            })?;
        }
        "udp" => {
            let local = if address.is_ipv4() {
                "0.0.0.0:0"
            } else {
                "[::]:0"
            };
            let sock = UdpSocket::bind(local)?;
            udp_options(&sock, CLIENT_TIMEOUT)?;
            sock.connect(address)?;
            client(gate, expect_blocked, |seq| {
                if sock.send(&payload(seq))? != SIZE {
                    return Err(io::Error::other("short UDP send"));
                }
                let size = sock.recv(&mut buf)?;
                valid(&buf[..size], seq)
            })?;
        }
        _ => return Err("invalid transport".into()),
    }
    Ok(())
}

fn main() -> std::process::ExitCode {
    match run() {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("PEER_FAIL {e}");
            std::process::ExitCode::FAILURE
        }
    }
}
