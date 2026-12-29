"""The private server for one chat. The assistant and the cards share it, as they do in a chat app on a phone.

Run it with the Python of the build that is being tried: python chat_server.py <free local port> [folder for books]
A chat without cards needs the folder, because there a finished book can only land in a file.
"""

from pathlib import Path
import sys

from petit_mcp import server

mcp = server.mcp
if len(sys.argv) > 2:
    server.book_folder = Path(sys.argv[2])
mcp.settings.host = "127.0.0.1"
mcp.settings.port = int(sys.argv[1])
mcp.run(transport="streamable-http")
