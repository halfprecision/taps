# Architecture

Taps has three parts:

- **Server** (`server/`): TypeScript on Bun. Owns bots, chats, memory in SQLite with FTS5, routines, and tools. Apple clients talk to it over REST and Server-Sent Events.
- **Apple app** (`apple/`): one SwiftUI codebase for iPhone, iPad, and Mac.
- **Sandbox** (`sandbox/`): an on-demand browser and desktop environment for computer-use tasks, kept separate so heavy browser workloads never slow the core server down.

Model providers plug in behind one driver interface, either through direct HTTP APIs or through command-line tools.
