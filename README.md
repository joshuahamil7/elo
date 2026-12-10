# elo

**elo** is a fast, stack-based math and physics language.

## Install

```bash
curl -s https://raw.githubusercontent.com/joshuahamil7/elo/main/elo_install.rb | ruby
```

## Usage

```bash
elo               # Start interactive REPL
elo "5 3 + ."     # Evaluate expression
elo program.elo   # Run script file
```

## Examples

### Arithmetic

```text
5 3 +        # 5 + 3 = 8
5 3 2 * +    # 5 + (3 * 2) = 11
2 3 ^        # 2^3 = 8
```

### Math Functions

```text
pi 2 / sin   # sin(π/2) = 1.0
pi 2 / cos   # cos(π/2) = 0.0
16 sqrt      # √16 = 4.0
```

### Physics & Constants

```text
5 9.8 *      # F = m * a (5 kg * 9.8 m/s²)
c print      # Print speed of light without popping
```

### Built-in Constants

| Constant | Value | Description |
| :--- | :--- | :--- |
| `pi` | `3.14159...` | Pi |
| `e` | `2.71828...` | Euler's number |
| `c` | `299792458` | Speed of light (m/s) |
| `g` | `9.80665` | Standard gravity (m/s²) |
| `G` | `6.67430e-11` | Gravitational constant |

### Operators & Keywords

* **Operators:** `+`, `-`, `*`, `/`, `^`
* **Functions:** `sin`, `cos`, `tan`, `sqrt`
* **Keywords:** `print`, `.` (prints top of stack)
