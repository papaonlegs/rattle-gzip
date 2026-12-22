# rattle-gzip

gzip (RFC 1952) framing and CRC-32 for [Rattle](https://github.com/anthropics/rattle),
in **plain Rattle** under `#![total]` and `#![never_panics]`.

Rattle already ships a formally verified DEFLATE decoder. `examples/zlib/inflate`
is the real thing — `inflate` carries
`ensures { specs.Inflates input.now out.new result }`, proved down to the
executable. What it does *not* ship is any way to read a `.gz`: the member
header, the trailer, and CRC-32, which appears nowhere in the Rattle tree at all.

This crate is exactly that missing layer and nothing more. **The decompression
is upstream's, unmodified** — this adds the envelope around it.

> **Status: experimental.** The proofs say it cannot crash or loop forever; the
> tests say it decompresses real archives correctly. Neither has had outside
> review.

## Use

```starlark
# MODULE.bazel
bazel_dep(name = "rattle_gzip", version = "0.1.1")

# Rattle publishes no versioned releases, so it still needs an override. A local
# checkout is required in practice: the compiler is produced by ./bootstrap.sh
# and is not in a fresh clone.
bazel_dep(name = "rattle")
local_path_override(module_name = "rattle", path = "../rattle/rattle")
```

```rattle
use rattle_gzip::{crc32, gunzip, is_gzip};

match gunzip(bytes) {
    Ok(plain) => { /* CRC-32 and ISIZE have both been checked */ }
    Err(e) => { /* BadMagic, Truncated, ChecksumMismatch, ... */ }
}
```

### API

```rattle
pub const DEFAULT_LIMIT: usize = 256 * 1024 * 1024;

pub fn gunzip(data: &[u8]) -> Result<Vec<u8>, GzipError>
pub fn gunzip_limited(data: &[u8], limit: usize) -> Result<Vec<u8>, GzipError>
pub fn crc32(data: &[u8]) -> u32
pub fn is_gzip(data: &[u8]) -> bool

pub enum GzipError {
    BadMagic, BadMethod, Truncated, BadDeflate,
    LengthMismatch, ChecksumMismatch, TooLarge, MultiMember,
}
```

No exported function has a precondition.

**Both integrity checks the format offers are enforced**: the decoded length
against ISIZE *and* the decoded bytes against the stored CRC-32. A gunzip that
skips them returns corrupted data without complaint, which for anything
downstream of an archive is worse than an error. One flipped bit in a real
release asset is caught — that is a test case, not a claim.

`crc32` is exported in its own right, because Rattle has no CRC-32 anywhere and
plenty of formats besides gzip want one.

### Two deliberate choices

**`MultiMember` is an error, not a silent truncation.** Concatenated gzip members
are legal, and this crate reads one. When bytes remain after the first member it
says so, rather than returning the first and dropping the rest. Losing data
quietly is the worse failure.

**`DEFAULT_LIMIT` caps the output.** ISIZE is four attacker-controlled bytes, so
without a cap a 20-byte file can ask a decoder to allocate 4 GiB. 256 MiB is far
beyond any source archive; `gunzip_limited` takes another value when a caller
genuinely needs one.

## What is proven, and what is only tested

> **On the two marks.** Rattle's reference defines `#[total]` as "it doesn't
> panic, and it ends", so `#![total]` already subsumes `#![never_panics]`: there
> is one guarantee here, not two that add up. `#![never_panics]` is kept as
> explicit documentation of intent, and because it is the narrower claim a reader
> is most likely to be checking for.

**Proven by the compiler** (`#![total]`, `#![never_panics]`): every function
terminates, and none can panic on any input — no overflow, no index out of
range, no shift past the word, no division by zero.

That property is the reason to bother here. A gzip member is attacker-shaped data
by construction: *its own header* says how far to skip, and *its own trailer*
says how much to allocate. Two of the obligations the compiler raised were in
exactly those places:

- **`at + 2 > data.len()`** — the bounds check after stepping over the optional
  FEXTRA, FNAME and FCOMMENT fields. `at` has just been advanced by lengths the
  member itself supplied, so that sum is the expression that overflows, and the
  check would have been the bug it was written to prevent. It is now
  `at > data.len() - 2`, safe because a full fixed header is already known to be
  present.
- **The `at ≤ len` invariant across two calls in a row.** `skip_nul_terminated`
  returns the offset past the NUL, and nothing bound that return, so the FCOMMENT
  call could not discharge its own precondition. It now carries
  `ensures { result ≤ length data.now }`, which is why it returns `0` for an
  unterminated field rather than `Option<usize>`: the bound is statable about a
  `usize`, where the equivalent for an option needs an option-lifted predicate.
  `0` is never a real answer, since the result is always at least `from + 1`.

**Not covered by `never_panics`:** heap exhaustion — the output `Vec` can fail to
allocate, and Rattle's contracts cover the heap's abort only for code using the
`try_` methods under a `limit`. Stack overflow likewise.

**Tested, not proven:** that it decompresses *correctly*. The DEFLATE step is
proved upstream; the framing around it is checked by the suite below.

## Tests

```bash
tests/make-fixtures.sh /tmp/rattle-gzip-fixtures
bazel run //tests/cases:cases -- /tmp/rattle-gzip-fixtures
```

17 cases, self-checking — exits non-zero on any failure:

| Group | What it checks |
|---|---|
| CRC-32 | `""`, `"a"`, the standard check value `crc32("123456789") == 0xcbf43926`, and the quick-brown-fox vector |
| Recognition | a zip file and empty input are not gzip members |
| Refusal | empty input, truncated header, a method other than DEFLATE, an unterminated FNAME field |
| **End to end** | a real GitHub release asset decompressed, verified **byte-identical to what the system gzip produces**, then handed to [`rattle-tar`](https://github.com/papaonlegs/rattle-tar) to pull `MODULE.bazel` out and confirm its declared version |
| Corruption | one flipped bit in the compressed stream is caught, and so is one flipped bit in the stored CRC-32 (since 0.1.1) |

The end-to-end case is the one worth having. Each piece passing alone does not
establish that the pieces fit together, and "gzip then tar, entirely in Rattle,
over bytes GitHub actually served" is the thing a caller wants to be true.

The harness is plain Rattle (since 0.1.1). Each check is a `#[total]` function
that writes into a report buffer, so the build proves the checks can't panic or
hang on any input; only `main`, which reads the fixtures and prints, is
`#[unconfined] #[partial]`. `rattle_tar` is a `dev_dependency`, resolved through
the registry in `.bazelrc`; in 0.1.0 the test target named `@rattle_tar` without
declaring it, so `bazel build //...` failed in a fresh checkout. These planted
bugs were each caught (exit 1) and then reverted:

- `crc32` without its final inversion: the four CRC-32 vectors and the
  end-to-end decompression fail;
- `gunzip` skipping the trailer's CRC-32 comparison: `a wrong CRC-32 in the
  trailer is caught` fails. Before that case was added, this bug passed every
  case, because the flipped bit in the stream breaks DEFLATE before the CRC is
  reached.

## Licence

MIT, for the framing in this repository.

The DEFLATE decoder it depends on is `examples/zlib/inflate` from the Rattle
repository, **Apache-2.0, copyright Anthropic PBC**. It is depended on, not
vendored or modified.
