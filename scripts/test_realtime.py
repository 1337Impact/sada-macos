"""Run the OpenAI WebSocket fixture locally with Python websockets 14+."""
import asyncio
import base64
import json
from pathlib import Path
import os
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

async def stream(ws):
    async def send(kind, **fields):
        await ws.send(json.dumps(dict(type=kind, **fields)))

    assert ws.request.path == "/v1/realtime?intent=transcription"
    config = json.loads(await ws.recv())
    assert config["session"]["audio"]["input"]["format"]["rate"] == 24000
    await send("session.updated")
    frame = json.loads(await ws.recv())
    assert frame["type"] == "input_audio_buffer.append"
    assert base64.b64decode(frame["audio"]) == bytes([42]) * 4800
    prefix = "conversation.item.input_audio_transcription."
    await send(prefix + "delta", item_id="a", delta="Draft")
    try:
        commit = await ws.recv()
    except ConnectionClosed:
        return
    assert json.loads(commit)["type"] == "input_audio_buffer.commit"
    await send("input_audio_buffer.committed", item_id="a")
    await send(prefix + "completed", item_id="a", transcript="Final text.")
    await ws.wait_closed()

async def main():
    async with serve(stream, "127.0.0.1", 18771):
        process = await asyncio.create_subprocess_exec(
            "swift", "test",
            cwd=Path(__file__).resolve().parents[1],
            env=dict(os.environ, SADA_TEST_WS_BASE="http://127.0.0.1:18771/v1"))
        return await process.wait()

if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
