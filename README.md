# zegis

A small Redis-style key-value store in Zig. You type commands like `SET`, `GET`
and `DEL` at a `zegis>` prompt, and the data is saved to `zegis.db`.

GitHub: https://github.com/CroxxN/zigis

## Requirements

Zig 0.16.0. No other dependencies.

## Setup

```
git clone https://github.com/CroxxN/zigis.git
cd zigis
```

## Compile

```
zig build-exe zegis.zig
```

## Run

```
./zegis
```

Type `HELP` for commands, `QUIT` to exit. To run the sample input:

```
./zegis < samples/sample_input.txt
```

## Test

```
zig test zegis.zig
```
