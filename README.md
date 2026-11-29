# build

build is a terminal runtime for coding agents. You talk to one master agent,
it fans work out to subagents, and a board keeps all of them on screen. A
background server owns the terminals, so closing the window does not stop work.

## Install

You need Rust and Zig 0.16.

```bash
cargo build --release
install -m 755 target/release/build-cli ~/.local/bin/build
```

Cargo reserves the name `build` for its own output, so the compiled binary is
called `build-cli` and is installed as `build`.

## Use

```bash
build --help
build --skill    # what agents are told about the runtime
```

Settings live in `~/.config/build/config.toml`. Print the defaults with
`build --default-config`.

## Develop

```bash
cargo nextest run
```

Read [`CLAUDE.md`](CLAUDE.md) and [`AGENTS.md`](AGENTS.md) before making changes.

## License and credit

build is a derivative of [herdr](https://github.com/herdrdev/herdr) and is licensed under the [Apache License 2.0](LICENSE).
