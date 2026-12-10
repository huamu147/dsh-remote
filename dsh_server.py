"""
DSH Remote — 电脑端配对服务
启动后在局域网内生成二维码，iOS 扫码连接，实现对话任务同步。

用法:
  python dsh_server.py                    # 默认端口 8080
  python dsh_server.py --port 9000        # 指定端口
  python dsh_server.py --qr               # 显示二维码

协议:
  - WebSocket JSON 消息
  - type: pair / pair_ack / message / task / tasks / ping / pong / select_task / request_tasks / error
"""

import argparse
import asyncio
import json
import os
import socket
import sys
import time
import uuid
from datetime import datetime
from typing import Optional

try:
    import qrcode
    HAS_QRCODE = True
except ImportError:
    HAS_QRCODE = False

try:
    import websockets
    HAS_WEBSOCKETS = True
except ImportError:
    HAS_WEBSOCKETS = False


# ── 全局状态 ──────────────────────────────────────────

CLIENTS: set = set()  # 已连接的 WebSocket 客户端
TASKS: dict = {}  # task_id -> list of messages
CURRENT_TASK: str = "default"
DEVICE_NAME: str = socket.gethostname() or "Computer"
DEVICE_ID: str = str(uuid.uuid4())[:8]

# ── QR 码生成 ────────────────────────────────────────

def get_local_ip() -> str:
    """获取本机局域网 IP。"""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


def generate_qr(url: str, show: bool = True):
    """生成配对二维码。"""
    if not HAS_QRCODE:
        print(f"[!] 需要 qrcode 库: pip install qrcode[pil]")
        print(f"    手动扫码地址: {url}")
        return

    qr = qrcode.QRCode(
        version=1,
        error_correction=qrcode.constants.ERROR_CORRECT_L,
        box_size=10,
        border=4,
    )
    qr.add_data(url)
    qr.make(fit=True)
    img = qr.make_image(fill_color="black", back_color="white")

    if show:
        print(f"\n  配对地址: {url}")
        print(f"  iOS 扫码连接\n")
        img.save("dsh_pair_qr.png")
        print(f"  二维码已保存: dsh_pair_qr.png")
        print(f"  或直接打开: {url}\n")

    return img


def build_pair_url(port: int) -> str:
    """构建 iOS 可扫描的配对 URL。"""
    ip = get_local_ip()
    ws_url = f"ws://{ip}:{port}"
    return f"dsh://pair?device={DEVICE_ID}&name={DEVICE_NAME}&ws={ws_url}"


# ── WebSocket 服务 ───────────────────────────────────

async def handler(websocket):
    """处理单个客户端连接。"""
    CLIENTS.add(websocket)
    print(f"  [+] 客户端连接: {websocket.remote_address}")

    try:
        # 发送配对确认
        await websocket.send(json.dumps({
            "type": "pair_ack",
            "deviceId": DEVICE_ID,
            "deviceName": DEVICE_NAME,
            "taskId": CURRENT_TASK,
        }))

        # 发送当前任务列表
        await websocket.send(json.dumps({
            "type": "tasks",
            "tasks": list(TASKS.keys()),
        }))

        # 发送当前任务的消息
        if CURRENT_TASK in TASKS:
            for msg in TASKS[CURRENT_TASK]:
                await websocket.send(json.dumps({
                    "type": "task",
                    "taskId": CURRENT_TASK,
                    "message": msg,
                }))

        async for raw in websocket:
            try:
                data = json.loads(raw)
                await handle_message(websocket, data)
            except json.JSONDecodeError:
                await websocket.send(json.dumps({
                    "type": "error",
                    "message": "无效的 JSON",
                }))
    except websockets.exceptions.ConnectionClosed:
        pass
    finally:
        CLIENTS.discard(websocket)
        print(f"  [-] 客户端断开: {websocket.remote_address}")


async def handle_message(websocket, data: dict):
    """处理客户端消息。"""
    msg_type = data.get("type", "")

    if msg_type == "pair":
        # 配对确认
        device_name = data.get("deviceName", "iOS Device")
        print(f"  [配对] {device_name} 已连接")
        await websocket.send(json.dumps({
            "type": "pair_ack",
            "deviceId": DEVICE_ID,
            "deviceName": DEVICE_NAME,
        }))

    elif msg_type == "message":
        # 客户端发来的消息 → 广播给所有客户端
        task_id = data.get("taskId", CURRENT_TASK)
        msg = data.get("message", {})
        print(f"  [消息] {task_id}: {msg.get('content', '')[:60]}")

        if task_id not in TASKS:
            TASKS[task_id] = []
        TASKS[task_id].append(msg)

        await broadcast({
            "type": "task",
            "taskId": task_id,
            "message": msg,
        })

    elif msg_type == "select_task":
        task_id = data.get("taskId", "default")
        global CURRENT_TASK
        CURRENT_TASK = task_id
        print(f"  [任务切换] → {task_id}")
        await broadcast({"type": "task_selected", "taskId": task_id})

    elif msg_type == "request_tasks":
        await websocket.send(json.dumps({
            "type": "tasks",
            "tasks": list(TASKS.keys()),
        }))

    elif msg_type == "ping":
        await websocket.send(json.dumps({"type": "pong"}))


async def broadcast(data: dict):
    """广播给所有客户端。"""
    if not CLIENTS:
        return
    msg = json.dumps(data)
    dead = set()
    for ws in CLIENTS:
        try:
            await ws.send(msg)
        except Exception:
            dead.add(ws)
    CLIENTS -= dead


# ── 电脑端消息发送（CLI 交互） ────────────────────────

async def cli_input_task():
    """从 stdin 读取电脑端消息并广播。"""
    loop = asyncio.get_event_loop()
    while True:
        # 在子线程中读取 stdin
        line = await loop.run_in_executor(None, sys.stdin.readline)
        if not line:
            break
        line = line.strip()
        if not line:
            continue

        msg = {
            "id": f"{int(time.time()*1000)}-c",
            "role": "assistant",
            "content": line,
            "timestamp": datetime.now().isoformat(),
            "taskId": CURRENT_TASK,
        }
        print(f"  [发送] {line[:60]}")
        await broadcast({
            "type": "task",
            "taskId": CURRENT_TASK,
            "message": msg,
        })


# ── 主入口 ────────────────────────────────────────────

async def main(port: int, show_qr: bool):
    if not HAS_WEBSOCKETS:
        print("[!] 需要 websockets 库: pip install websockets")
        sys.exit(1)

    pair_url = build_pair_url(port)
    generate_qr(pair_url, show_qr)

    print(f"\n  DSH Remote 配对服务")
    print(f"  设备: {DEVICE_NAME} ({DEVICE_ID})")
    print(f"  地址: ws://{get_local_ip()}:{port}")
    print(f"  客户端数: {len(CLIENTS)}")
    print(f"\n  在此输入消息发送给 iOS 设备 (Ctrl+C 退出):\n")

    # 启动 WebSocket 服务
    async with websockets.serve(handler, "0.0.0.0", port):
        # 启动 CLI 输入
        await cli_input_task()


def serve_forever(port: int, show_qr: bool = True):
    """启动服务并保持运行。"""
    try:
        asyncio.run(main(port, show_qr))
    except KeyboardInterrupt:
        print("\n  服务已停止")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="DSH Remote 电脑端配对服务")
    parser.add_argument("--port", "-p", type=int, default=8080, help="WebSocket 端口")
    parser.add_argument("--qr", action="store_true", help="显示二维码")
    parser.add_argument("--no-qr", action="store_true", help="不显示二维码")
    args = parser.parse_args()

    show_qr = args.qr and not args.no_qr
    serve_forever(args.port, show_qr)
