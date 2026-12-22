# AgentDesk

**Give your AI agent its own Windows desktop on the same PC, so it never touches your mouse, keyboard or clipboard.**

给 AI 一台「自己的电脑」：同一台 Windows 里，AI 在它自己的桌面上用它自己的鼠标键盘干活，你照常用你的电脑，谁也不抢谁。

No VM, no cloud, no extra licence for the desk itself. It uses the Remote Desktop host that ships with Windows Pro: each agent is a standard local user that connects to `127.0.0.x` (the machine itself) and gets a full, separate interactive session with its own screen, input, clipboard and browser profile.

We have run four of these desks side by side on one Windows 11 Pro workstation since November 2026: one handles insurance-claim paperwork, one does job-hunting legwork, one runs our social accounts, one edits video for a client. The owner keeps working on the same machine the whole time.

[中文说明](#中文说明)

---

## Why not just let the agent use my desktop?

| | Agent on your own desktop | VM / cloud sandbox | **AgentDesk** |
|---|---|---|---|
| You can keep typing while it works | No, one mouse, one keyboard | Yes | **Yes** |
| Extra RAM / disk | none | a whole guest OS | **one extra user session, no guest OS** |
| Real Windows apps, real browser logins | yes | separate install | **yes, same machine, same apps** |
| Several agents at once | no | one VM each | **one user each, up to 9 here** |
| Watch or take over | it's your screen | VM console | **open the RDP window, agent pauses** |

## How it works

```mermaid
flowchart LR
  subgraph Console["Your session (console)"]
    You["You: mouse, keyboard, apps"]
    Agent["Agent code (Claude Code, Codex, your script)"]
    Client["agentdesk.py client"]
    Check["Test-AgentDesk.ps1 (pre-flight gate)"]
    RDP["mstsc window, minimized"]
  end
  subgraph Desk["Session 2: user agent1"]
    Bridge["AgentDesk.Bridge.ps1 on 127.0.0.1:47600"]
    Apps["Chrome, WeChat, Excel... with agent1's own profile"]
  end
  Agent --> Client
  Client -- "1. check" --> Check
  Client -- "2. HTTP + X-Token" --> Bridge
  Bridge -- "SendInput / screenshot inside session 2 only" --> Apps
  RDP -. "keeps session 2 alive and rendering" .- Desk
```

1. `New-AgentDesk.ps1` creates a standard user (not admin), a random password stored with DPAPI, a 256-bit bridge token, a locked-down `.rdp` file (no clipboard, drive, printer or audio redirection) and a scheduled task that starts the bridge whenever that user logs on.
2. `Start-AgentDesk.ps1` connects to `127.0.0.(N+1)` and minimizes the client **without activating it**. `RemoteDesktop_SuppressWhenMinimized=2` keeps the desk rendering while minimized, so screenshots and clicks keep working.
3. The bridge runs **inside** the agent's session and listens on loopback only. It moves the mouse along human-like curves, types (including Chinese and emoji), presses key combos, scrolls, drags, launches programs and takes screenshots, all in that session.
4. Before every input action the client runs `Test-AgentDesk.ps1`. It refuses to act unless the bridge answers as the right user, in its own session (never your console), **and the desk window is minimized or hidden**. Open the window to watch and the agent stops; minimize it and the agent carries on.

### The lesson behind rule 4

One afternoon our pointer jumped 202 pixels in 32 ms with nobody touching the mouse. The agent desks were isolated, but their four RDP windows were sitting open on the second monitor. Twice, the jump came 133 ms and 185 ms after an agent screenshot. The RDP protocol does let a session ask the client to move the pointer ([MS-RDPBCGR pointer position update](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpbcgr/3058381e-c856-4b26-a93c-d8f5514f8c3c)). We minimized the four windows and watched for nine minutes while the agents kept paging and screenshotting: no more jumps. Since then the gate makes "window minimized" a hard precondition.

## Requirements

- Windows 10/11 **Pro, Enterprise or Education**, or Windows Server (Home has no RDP host).
- Windows PowerShell 5.1 (built in). Python 3.9+ for the client (standard library only).
- **Concurrent sessions.** Client editions of Windows allow one active RDP session per machine; connecting a desk would log your console off. Windows Server allows more. On Pro, people use a multi-session enabler such as [RDPControl](https://github.com/fabianosrc/RDPControl). It patches a system file, so read its notes and your licence terms first. AgentDesk does not ship or apply any patch.

## Quick start

```powershell
# elevated PowerShell, in the repo folder
.\src\New-AgentDesk.ps1 -Name agent1 -Index 1 -AutoStart
.\src\Start-AgentDesk.ps1 -Name agent1
.\src\Test-AgentDesk.ps1 -Name agent1        # {"inputReady":true,...}  exit 0
```

```bash
python client/agentdesk.py --desk agent1 health
python client/agentdesk.py --desk agent1 run notepad.exe
python client/agentdesk.py --desk agent1 type "你好，这段字是 AI 在它自己的桌面上打的"
python client/agentdesk.py --desk agent1 key ctrl+s
python client/agentdesk.py --desk agent1 shot          # returns the PNG path
```

```python
from agentdesk import Desk

d = Desk.from_name("agent1")
d.require_ready()                 # raises NotReady while you are watching the desk
d.click(640, 400)
d.type("hello from my own desk")
print(d.shot()["path"])
```

A second agent is `-Name agent2 -Index 2` (IP `127.0.0.3`, port `47601`), and so on up to 9.

### Give the desk to Claude Code / Codex

Put this in the project's `CLAUDE.md` or `AGENTS.md`:

```
You have your own Windows desktop called agent1. Never use the host mouse or keyboard.
Before any input run: python client/agentdesk.py --desk agent1 check   (stop unless exit 0)
Then use: health | shot | click X Y | type TEXT | key COMBO | scroll N | drag X1 Y1 X2 Y2 | run FILE
Look at the PNG from `shot` before and after every click.
```

## Bridge API

`POST http://127.0.0.1:<port><path>` with header `X-Token: <token>` and a JSON body.

| Path | Body | Notes |
|---|---|---|
| `/health` | `{}` | user, session id, cursor, screen size |
| `/shot` | `{"name": "a.png"}` optional | PNG saved in the desk's `shots` folder; keeps the newest 400 |
| `/click` | `x, y, button?, count?, shot?` | human-like path, then press |
| `/move` | `x, y` | |
| `/type` | `text` | ASCII as real key presses, anything else as Unicode input |
| `/key` | `keys` e.g. `ctrl+shift+t` | |
| `/scroll` | `clicks` (negative = down), `x?, y?` | |
| `/drag` | `x1, y1, x2, y2, ms?` | |
| `/run` | `file, args?` | starts a program in the desk |
| `/exec` | `cmd, timeout?` | PowerShell inside the desk. **Off** unless the bridge was started with `-AllowExec` |

## Security model

- Bridge binds to loopback only and checks a random 256-bit token (case-sensitive) on every request.
- Each agent is a standard user. It cannot read your profile or other desks' folders unless you grant it.
- Clipboard, drives, printers, smart cards, COM ports and audio are not redirected between your session and the desk.
- `/exec` is disabled by default.
- Treat the token like a password: anyone who can read it can drive that desk.

## Tests

```bash
python tests/test_agentdesk.py
```

Ten client tests use a fake bridge over real HTTP. Two more run on Windows only: they parse every script with the PowerShell parser, then start the real bridge in your session and call only `/health`, a wrong token and a disabled `/exec`, so no input is sent and no screenshots are taken.

---

## 中文说明

**一句话**：Windows 自带远程桌面，让电脑「自己连自己」。每个 AI 分一个普通账号，在它自己的桌面里用自己的鼠标、键盘、剪贴板和浏览器干活。你在前面照常打字、开会、打游戏，它在后面点它的，谁也不抢谁。

不装虚拟机，不上云，一台电脑能同时开好几个。我们自己一台 Win11 专业版同时跑着四个：一个做车险理赔资料，一个帮人找工作，一个管自媒体账号，一个给客户剪视频。

**三步用起来**

1. 管理员 PowerShell 跑 `.\src\New-AgentDesk.ps1 -Name agent1 -Index 1 -AutoStart`，自动建好账号、令牌、远程桌面文件和开机任务。
2. `.\src\Start-AgentDesk.ps1 -Name agent1` 连上，窗口会自己缩到任务栏，不抢焦点。
3. 让 AI 用 `python client/agentdesk.py --desk agent1 click 640 400` 这类命令干活。

**安全规矩**：AI 每次动手前先跑一遍检查。桥要能答上话、账号要对、会话要独立，而且远程桌面窗口必须是收起来的。你把窗口点开想看看它在干嘛，它就先停手；你收起来，它再接着干。

**注意**：Windows 家庭版没有远程桌面主机。专业版默认同一时间只允许一个远程会话，想边用边让 AI 干活，需要 Windows Server，或者第三方多会话方案（比如 RDPControl，要改系统文件，先看清它的说明和授权条款）。本项目不带、也不替你打任何补丁。

---

## Support / 打赏

If this project saved you time, you can buy the author a coffee in crypto. Thank you!
如果这个项目帮到了你，欢迎用加密货币打赏支持，谢谢！

| Network | Asset | Address |
|---|---|---|
| TRON (TRC20) | USDT | `TNGdTwE6opH6rmUyoG1JUR7FSyEb4k273R` |
| Ethereum / BNB Chain / Polygon | USDT | `0x59c43144a862b351fa1086ae842d1327c9d91613` |
| Ethereum / Arbitrum / Base | ETH | `0x59c43144a862b351fa1086ae842d1327c9d91613` |
| Bitcoin | BTC | `1RS6tWXHregLfEsiPzVUCUBuhgDg5uTSV` |
| Solana | USDT | `HZguEXfTtLChNdJTxAYCbcGscaqikz8JYrEpUhEyeVd9` |

Please send only the listed asset on the listed network — other tokens or networks may be lost.
请按表中对应的网络转对应的币种，转错币种或网络可能无法找回。

## License

MIT © 2026 tommyapi. Built by [tommyapi.com](https://tommyapi.com).
