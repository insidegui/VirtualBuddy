# /// script
# requires-python = ">=3.11"
# dependencies = ["mcp==1.30.0"]
# ///

"""Expose input and screenshots for one running VirtualBuddy VM over MCP stdio."""

import argparse
import asyncio
from typing import Literal

from mcp.server.fastmcp import FastMCP, Image


def server_for(vm: str, vbctl: str) -> FastMCP:
    server = FastMCP(
        "VirtualBuddy",
        instructions=f"Control the running VM {vm!r}. Coordinates are screenshot pixels from the top left.",
    )

    async def run(*args: str, data: bytes | None = None) -> bytes:
        process = await asyncio.create_subprocess_exec(
            vbctl, *args,
            stdin=asyncio.subprocess.PIPE if data is not None else asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            async with asyncio.timeout(90):
                output, error = await process.communicate(data)
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()
        if process.returncode:
            raise RuntimeError(error.decode(errors="replace").strip() or "vbctl failed")
        return output

    async def send(action: str, *args: str, data: bytes | None = None) -> str:
        output = await run("input", action, "--no-launch", vm, *args, data=data)
        return output.decode().strip()

    @server.tool()
    async def screenshot() -> Image:
        """Capture the VM display. Take a fresh screenshot after resizing the window."""
        return Image(data=await run("screenshot", "--no-launch", vm), format="png")

    @server.tool()
    async def key(chord: str) -> str:
        """Press a key, e.g. return, escape, tab, delete, left, f5, command+shift+g, control+option+a."""
        return await send("key", "--", chord)

    @server.tool()
    async def type_text(text: str) -> str:
        """Type printable US ASCII, tabs and newlines on a US keyboard, up to 4096 bytes."""
        return await send("type", data=text.encode())

    @server.tool()
    async def move(x: int, y: int) -> str:
        """Move the guest pointer to a screenshot pixel."""
        return await send("move", str(x), str(y))

    @server.tool()
    async def click(
        x: int,
        y: int,
        button: Literal["left", "right", "middle"] = "left",
        count: int = 1,
        modifiers: list[Literal["command", "shift", "option", "control"]] | None = None,
    ) -> str:
        """Click a screenshot pixel once, twice or three times, optionally holding modifier keys."""
        flags = [arg for name in modifiers or [] for arg in ("--modifier", name)]
        return await send("click", str(x), str(y), "--button", button, "--count", str(count), *flags)

    @server.tool()
    async def drag(x: int, y: int, to_x: int, to_y: int) -> str:
        """Drag with the left mouse button between two screenshot pixels."""
        return await send("drag", str(x), str(y), str(to_x), str(to_y))

    @server.tool()
    async def scroll(dx: int = 0, dy: int = 0) -> str:
        """Send horizontal and vertical wheel deltas at the current pointer. Direction follows guest scroll settings."""
        return await send("scroll", "--dx", str(dx), "--dy", str(dy))

    return server


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vm", help="VM name, UUID or absolute bundle path")
    parser.add_argument("--vbctl", default="vbctl", help="Path to the matching vbctl executable")
    args = parser.parse_args()
    server_for(args.vm, args.vbctl).run(transport="stdio")
