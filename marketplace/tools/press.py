"""A press that speaks Modbus TCP, for sandbox-e2e.sh: 21.5 degrees and running,
and 85.3 degrees from a minute after it was first read."""
import socketserver
import struct
import time

first = None


class Press(socketserver.BaseRequestHandler):
    def exactly(self, size):
        data = b""
        while len(data) < size:
            more = self.request.recv(size - len(data))
            if not more:
                raise ConnectionError
            data += more
        return data

    def handle(self):
        global first
        try:
            while True:
                transaction, _, length, unit = struct.unpack(">HHHB", self.exactly(7))
                function, _, count = struct.unpack(">BHH", self.exactly(length - 1)[:5])
                first = first or time.monotonic()
                hot = time.monotonic() - first > 60
                if function in (1, 2):  # coils, discrete inputs
                    body = bytes([1] + [0] * ((count - 1) // 8))
                else:  # registers
                    body = struct.pack(">h", 853 if hot else 215) + b"\0" * 2 * (count - 1)
                answer = struct.pack(">BBB", unit, function, len(body)) + body
                self.request.sendall(struct.pack(">HHH", transaction, 0, len(answer)) + answer)
        except (ConnectionError, struct.error):
            pass


socketserver.ThreadingTCPServer.allow_reuse_address = True
socketserver.ThreadingTCPServer(("", 5020), Press).serve_forever()
