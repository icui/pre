"""Exercise Mac run recovery across the LAN while Linux lacks task execution.

Run from the repository root after packaging the server. Each direction of
the inner SSH stream goes out and back through cat on the trusted SSH alias.
Only loopback listens. The relay receives encrypted SSH traffic.
"""
import os
import socket
import subprocess
import tempfile
import threading


def pump(source, target, ssh):
    try:
        subprocess.run(ssh + ["cat"], stdin=source, stdout=target)
    finally:
        try:
            target.shutdown(socket.SHUT_WR)
        except OSError:
            pass  # The test deliberately disconnects.


def listen(listener, ssh, stop):
    listener.settimeout(0.2)
    while not stop.is_set():
        try:
            client, _ = listener.accept()
        except socket.timeout:
            continue
        server = socket.create_connection(("127.0.0.1", 22))
        for source, target in ((client, server), (server, client)):
            threading.Thread(target=pump, args=(source, target, ssh), daemon=True).start()
        del client, server, source, target


def main():
    alias = os.environ.get("PRE_LIVE_ALIAS", "nuc")
    with tempfile.TemporaryDirectory() as directory, socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        ssh = ["ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
               "-S", directory + "/control"]
        subprocess.run(ssh + ["-MNf", "--", alias], check=True)
        stop = threading.Event()
        relay = ssh + ["-T", "--", alias]
        thread = threading.Thread(target=listen, args=(listener, relay, stop))
        thread.start()
        try:
            env = dict(os.environ, PRE_LIVE_SSH="1",
                       PRE_RECOVERY_RELAY_PORT=str(listener.getsockname()[1]))
            subprocess.run(["timeout", "180", "scripts/test.sh", "--filter", "lostPreparationReply"],
                           env=env, check=True)
        finally:
            stop.set()
            thread.join()
            subprocess.run(ssh + ["-O", "exit", "--", alias])


if __name__ == "__main__":
    main()
