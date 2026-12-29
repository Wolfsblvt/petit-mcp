"""The private server for one chat. The assistant and the cards share it, as they do in a chat app on a phone.

Run it with the Python of the build that is being tried: python chat_server.py <free local port>
"""

import sys

from petit_mcp.server import mcp

mcp.settings.host = "127.0.0.1"
mcp.settings.port = int(sys.argv[1])
mcp.run(transport="streamable-http")
