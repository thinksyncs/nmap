"""Temporary raw TCP/TLS transport for the local HTTP fixture only."""
import asyncio
import contextlib
from pathlib import Path
import ssl
import sys

async def relay(client, encrypted):
    upstream = None
    tasks = []
    try:
        backend, upstream = await asyncio.wait_for(asyncio.open_connection("127.0.0.1", 18080), 5)

        async def copy(reader, writer):
            while chunk := await reader.read(65536):
                writer.write(chunk)
                await writer.drain()
            if writer.can_write_eof():
                writer.write_eof()
            else:
                writer.close()

        tasks = [asyncio.create_task(copy(client, upstream)), asyncio.create_task(copy(backend, encrypted))]
        await asyncio.wait_for(asyncio.gather(*tasks), 45)
    except (OSError, TimeoutError, ssl.SSLError):
        pass
    finally:
        for task in tasks:
            task.cancel()
        for writer in (upstream, encrypted):
            if writer:
                writer.close()
        for writer in (upstream, encrypted):
            if writer:
                with contextlib.suppress(OSError, TimeoutError):
                    await asyncio.wait_for(writer.wait_closed(), 2)

async def main():
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(Path(sys.argv[1]), Path(sys.argv[2]))
    port = int(sys.argv[3]) if len(sys.argv) > 3 else 18443
    if port not in (443, 18443):
        raise ValueError("Unexpected test port")
    async with await asyncio.start_server(relay, "127.0.0.1", port, ssl=context,
                                          ssl_handshake_timeout=5) as server:
        print("TLS loopback listener ready", flush=True)
        await server.serve_forever()

if __name__ == "__main__":
    asyncio.run(main())
