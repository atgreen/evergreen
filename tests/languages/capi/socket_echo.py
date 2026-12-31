# CPython 3.14's own _socket and select extension modules, loaded
# unchanged: a TCP echo over the loopback interface in one process.
import _socket, select
try:
    import evergreen
    collect = evergreen.collect_garbage
except ImportError:
    import gc
    collect = gc.collect

AF_INET, SOCK_STREAM = _socket.AF_INET, _socket.SOCK_STREAM
print(AF_INET, SOCK_STREAM, _socket.SOL_SOCKET > 0, _socket.has_ipv6, _socket.htons(1) == 256,
      _socket.inet_aton("127.0.0.1"), _socket.inet_ntoa(b"\x7f\x00\x00\x01"), _socket.ntohl(_socket.htonl(12345)))

server = _socket.socket(AF_INET, SOCK_STREAM)
server.setsockopt(_socket.SOL_SOCKET, _socket.SO_REUSEADDR, 1)
server.bind(("127.0.0.1", 0))
server.listen(1)
host, port = server.getsockname()
print(type(server).__name__, host, port > 0, server.family == AF_INET, server.type == SOCK_STREAM,
      server.getsockopt(_socket.SOL_SOCKET, _socket.SO_REUSEADDR) != 0, server.fileno() > 2)

# Nothing to accept yet: select times out.
print(select.select([server], [], [], 0.05))
client = _socket.socket(AF_INET, SOCK_STREAM)
client.connect((host, port))
collect()
ready, _, _ = select.select([server, client], [], [], 5)
print(len(ready), ready[0] is server)
fd, address = server._accept()
connection = _socket.socket(AF_INET, SOCK_STREAM, 0, fd)
print(address[0], address[1] == client.getsockname()[1], connection.getpeername() == client.getsockname())

for message in (b"ping", b"x" * 5000, bytes(range(256)), "text é".encode()):
    assert client.send(message) == len(message)
    received = b""
    while len(received) < len(message):
        assert select.select([connection], [], [], 5)[0] == [connection]
        received += connection.recv(4096)
    collect()
    connection.sendall(received.upper())
    echoed = b""
    while len(echoed) < len(message):
        ready, writable, _ = select.select([client], [client], [], 5)
        assert ready == [client] and writable == [client]
        echoed += client.recv(4096)
    print(len(message), echoed == message.upper(), echoed[:12])

# Timeouts and errors.
client.settimeout(0.05)
print(client.gettimeout(), _socket.getdefaulttimeout())
try:
    client.recv(10)
except TimeoutError as e:
    print("TimeoutError", isinstance(e, OSError), e)
connection.close()
client.settimeout(None)
print(client.recv(10), connection.fileno())
for attempt in (lambda: connection.send(b"x"), lambda: _socket.socket(AF_INET, SOCK_STREAM).connect(("127.0.0.1", 1)),
                lambda: client.connect("not an address"), lambda: _socket.inet_aton("999.1.1.1"),
                lambda: select.select([object()], [], [], 0)):
    try:
        print(attempt())
    except OSError as e:
        print(type(e).__name__, e.errno, isinstance(e, _socket.error))
    except TypeError as e:
        print("TypeError", e)
client.close()
server.close()

# poll, where the platform has it.
a, b = _socket.socketpair()
poller = select.poll()
poller.register(a, select.POLLIN)
print(poller.poll(10))
b.send(b"wake")
events = poller.poll(1000)
print(len(events), events[0][0] == a.fileno(), bool(events[0][1] & select.POLLIN), a.recv(10))
poller.unregister(a)
a.close(); b.close()
print(_socket.gethostbyname("localhost"), _socket.getaddrinfo("127.0.0.1", 80, AF_INET, SOCK_STREAM)[0][4])
