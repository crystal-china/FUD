# FUD benchmarks: TCP_NODELAY and an Alpine performance regression

Measured on December 30, 2026. FUD is a small File Upload Download server written
in Crystal using the standard library, without a web framework or database.
It streams uploads and downloads, bounds upload bytes and concurrency, and
publishes completed uploads atomically. Uploads currently accept supported image
formats; arbitrary file types are planned. Existing files can be downloaded.

This report has three main findings:

1. FUD can deliver competitive throughput with modest memory usage.
2. `TCP_NODELAY` is a crucial optimization for this workload. Enabling it on
   accepted TCP connections removed a large latency bottleneck without changing
   HTTP buffering, validation, limits or timeouts.
3. Alpine builds showed a substantial regression in some workloads, particularly
   small-file downloads with multiple workers. Both static and dynamic Alpine
   builds were affected; the underlying cause remains unresolved.

These are local measurements, not claims about Internet throughput or a universal
ranking of languages and servers. All tested binaries were **AMD64/x86_64**.
"Native" below means the host glibc build, not a different CPU architecture.

## Environment and methodology

| Component | Tested configuration |
| --- | --- |
| Host | AMD Ryzen 7 7840HS, 8 cores / 16 threads, approximately 61 GiB RAM |
| OS | Linux 7.3.11-x64v3-xanmod1-1 |
| Native compiler | Crystal 1.22.2 `[1447d239f]`, LLVM 23.1.7 |
| Native libraries | glibc 2.44, OpenSSL 4.1.1, Boehm GC 8.2.12 |
| Filesystem | Btrfs, `compress=zstd:3`; warm OS page cache |
| Transport | HTTP/1.1 over loopback, no TLS, reverse proxy or response compression |
| CPU affinity | Server: CPU 0 or 0-3; clients: CPU 4-7 |
| Build | Release mode; access/upload logs disabled |

These CPU sets use separate physical cores on this particular host. They are
process affinity settings, not isolation from other system activity. CPU frequency
and temperature were not fixed. Other machines should choose their own CPU sets.

| Input | Exact size | Use |
| --- | ---: | --- |
| Random binary | 8,192 bytes | Downloads only |
| Real WebP map image | 445,718 bytes, 435.3 KiB | Uploads and downloads |
| Real JPEG | 5,237,088 bytes, 4.994 MiB | Uploads and downloads |

Downloads used `wrk`, four client threads and 32 connections. Uploads used curl,
four concurrent transfers, one file per request. FUD used its default 5 MiB file
limit and upload concurrency limit. Three rounds were run in alternating order;
tables report medians. Throughput in MiB/s counts file bodies, not HTTP headers.

The initial cross-server tests used 2-second wrk rounds and 160/40 uploads per
round for the medium/large images. The final native FUD verification used
3-second rounds and 120/32 uploads. The isolated Alpine retest used 8-second
rounds. These are short diagnostic benchmarks, not sustained capacity tests.

## Native FUD compared with other servers

The FUD rows below are the final native release build, with `TCP_NODELAY` enabled
in commit `919a6e8`. There are no pre-optimization rows in these tables.
Competitor rows come from the earlier same-day tests on the same machine and
inputs, not a simultaneous rerun against the final FUD binary. Differences in
round length and upload count are described above; small percentage differences
should not be interpreted as a meaningful ranking.

| Server | Tested version/source |
| --- | --- |
| FUD | `919a6e8`, native Crystal release build |
| Nginx | 1.30.9, official AMD64 Alpine image, host networking, `sendfile on` |
| Caddy | Official 2.11.9 Linux AMD64 release |
| dufs | Installed 0.45.0 |
| miniserve | Official 0.35.0 x86_64 musl release |
| Patchy | Local checkout `572535304f4dc5a6fd5b5ccc50e686dd3681dd54` |
| transfer_more | Local checkout `73fc07156e24438c3165fbe79e1eac148640efd0` |

### Downloads: four-core budget, 32 connections

| Server | 8 KiB requests/s | 435 KiB MiB/s | Near-5 MiB MiB/s | 435 KiB p99 |
| --- | ---: | ---: | ---: | ---: |
| Nginx | 246,445 | 15,557 | 15,246 | 1.36 ms |
| **FUD, TCP_NODELAY enabled** | **69,199** | **9,768** | **10,735** | **4.88 ms** |
| Caddy | 77,981 | 5,459 | 5,817 | 12.89 ms |
| dufs | 711 | 360 | 3,945 | 49.87 ms |
| miniserve | 765 | 317 | 3,306 | 48.92 ms |
| Patchy, application cache disabled | 1,267 | 339 | 1,353 | 60.87 ms |
| transfer_more | 21,249 | 1,333 | 2,973 | 13.84 ms |

The wrk outputs collected for these tables do not include p95. It cannot be
reconstructed from p99 and is intentionally not invented.

Nginx uses `sendfile`; FUD uses user-space `IO.copy` with response-length checks.
These cached loopback numbers are not disk or WAN bandwidth measurements.
Other servers were not exhaustively tuned or patched to match FUD's TCP settings.
Some also showed waiting behavior; this does not establish a language-level
performance advantage. Patchy's application download route is not equivalent to
Nginx directly serving Patchy's stored files.

### Uploads: four-core budget, four concurrent transfers

| Server | 435 KiB MiB/s | 435 KiB p95 | 435 KiB p99 | Near-5 MiB MiB/s |
| --- | ---: | ---: | ---: | ---: |
| **FUD, multipart** | **653** | **2.90 ms** | **3.36 ms** | **1,431** |
| dufs, native PUT | 919 | 1.86 ms | 3.83 ms | 1,010 |
| miniserve, multipart | 1,108 | 1.60 ms | 2.95 ms | 2,204 |
| Patchy, multipart | 54 | 37.22 ms | 50.30 ms | 409 |
| transfer_more, multipart | 811 | 2.35 ms | 3.47 ms | 1,075 |

Nginx and Caddy were configured as read-only static servers, so they have no
upload results here. These services do different work: FUD checks image signatures
and actual bytes, limits concurrency and atomically publishes temporary files;
Patchy also manages metadata and file detection. Patchy's thumbnails, checksums,
rate limiting, application cache, S3 and automatic deletion were disabled.

Percentiles are client-observed, end-to-end transfer latency, including the
response, not isolated server CPU time. Upload percentiles from small sample sets
are especially sensitive to scheduling and writeback.

The final FUD verification completed 60 test cases without HTTP/socket errors.
All 1,824 uploaded files were individually checked against the input SHA-256.
Its test suite passed: 89 examples, zero failures/errors. The earlier independent
curl comparison saved all 7,200 uploads, checking counts and the first/last file
hashes per batch. A separate chunked-upload client produced errors with some
competitors; those results were excluded, not counted as valid throughput.

## Why TCP_NODELAY mattered

The production change is in `FUD::Server#dispatch`, before handling the accepted
connection:

```crystal
io.tcp_nodelay = true if io.is_a?(TCPSocket)
```

In the final paired native test, this improved four-worker 435 KiB downloads by
about **31x** and uploads by about **17x**, with much lower tail latency.
The HTTP server still uses buffered IO; this does not flush every application
write or remove upload safety checks.

The initial throughput tests did not include packet capture. A subsequent
standard-library-only experiment confirmed ACK-dependent stalls, as detailed
below. The improvement is workload-dependent: one-worker near-5 MiB download throughput barely changed.
Small-file results were noisy; the four-worker median changed by about -1.7%,
much less than the run-to-run variation. Real proxy/TLS paths and external-network
packet costs were not measured, so this is not a claim that TCP_NODELAY has no
trade-offs.

### Follow-up: standard-library reproduction and packet evidence

On December 31, a release-compiled server using only `require "http/server"`
reproduced the delay with `HTTP::StaticFileHandler`, without FUD or its upload,
download, timeout or concurrency implementations. A generated 445,718-byte binary
file was sufficient; no original image was needed.

A Python standard-library client made sequential requests over one persistent
connection, with client TCP_NODELAY enabled in both cases. Every response was
fully read and checked for consistent size/hash. Each run used ten warmup and
40 measured requests, with three rounds in alternating server-option order.
No application sleeps or forced ACK settings were used. The split-response route
explicitly flushed `A` and `B` separately; the static-file route used the normal
handler, without artificial flushes.

Three-round median latencies, milliseconds; traced runs excluded:

| Standard-library response | Default p50 | NODELAY p50 | Default p99 | NODELAY p99 |
| --- | ---: | ---: | ---: | ---: |
| Buffered Hello World, 11 bytes | 0.041 | 0.043 | 0.081 | 0.054 |
| One memory write, 445,718 bytes | 0.095 | 0.087 | 0.171 | 0.174 |
| StaticFileHandler, same-sized file | 43.655 | 0.171 | 47.737 | 0.203 |
| Explicitly flushed A then B, 2 bytes | 44.012 | 0.047 | 48.023 | 0.059 |

Loopback capture used tcpdump with full snapshots and immediate mode. Separate
diagnostic runs also traced socket `write` calls with strace; their timings were
not included in the latency table. For one static-file response, with the previous
data segment as time zero:

| Event | Relative time |
| --- | ---: |
| Previous server data ends at TCP sequence 4,852,564 | 0 ms |
| Socket write of the next 32,768 bytes returns successfully | +0.058 ms |
| Socket write of the final 19,734 bytes returns successfully | +0.127 ms |
| Client ACK 4,852,564 arrives; advertised window 268,288 bytes | +40.827 ms |
| Server sends the queued 52,502 bytes starting at sequence 4,852,564 | +40.848 ms |

The tail was already in the kernel, not waiting in HTTP's user-space buffer.
It was sent approximately **21 microseconds after the ACK**, after waiting more
than 40 ms. A separate split-response trace showed a one-byte `B` write accepted
by the kernel about 43.6 ms before it appeared in the capture, then sent about
15 microseconds after the ACK.

In the untraced captures, the default static-file route had 42 within-response
data gaps of at least 20 ms across 50 total requests; NODELAY had none. All 42
gaps ended with an ACK followed by the queued tail, with no retransmissions or
zero-window events in either static-file capture. The same pattern reproduced
with the FUD binaries. These observations directly support Nagle/delayed-ACK
interaction for this workload; they do not prove all HTTP responses are affected.
Loopback offloading can merge packets, so captured sizes are not physical-wire
packet counts.

The smallest server needed for this file-transfer reproduction is:

```crystal
require "http/server"

class TestServer < HTTP::Server
  protected def dispatch(io)
    if io.is_a?(TCPSocket) && ENV["NODELAY"]? == "1"
      io.tcp_nodelay = true
    end

    super
  end
end

handler = HTTP::StaticFileHandler.new(".")
server = TestServer.new([handler])

server.bind_tcp(
  "127.0.0.1",
  18080,
)
server.listen
```

In a disposable directory containing this standalone `server.cr`:

```bash
head -c 445718 /dev/zero > file.bin
crystal build server.cr --release -o server
NODELAY=0 ./server
# Restart with NODELAY=1 ./server for the other case.
```

Use the following client in another terminal. It needs only Python's standard
library, retains one connection and does not depend on FUD:

```python
import http.client
import socket
import statistics
import time

client = http.client.HTTPConnection("127.0.0.1", 18080, timeout=5)
client.connect()
sock = client.sock
sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
times = []

try:
    for index in range(50):
        start = time.perf_counter_ns()
        client.request("GET", "/file.bin")
        response = client.getresponse()
        body = response.read()
        elapsed = (time.perf_counter_ns() - start) / 1e6
        assert response.status == 200
        assert len(body) == 445718 and not any(body)
        assert client.sock is sock
        if index >= 10:
            times.append(elapsed)
finally:
    client.close()

times.sort()
print("p50_ms", statistics.median(times), "p99_ms", times[int((len(times)-1)*.99)])
```

These exact minimal server/client examples were also tested with the zero-filled
file: p50 was 42.288 ms by default and 0.199 ms with NODELAY; p99 was 46.431 ms
and 0.265 ms respectively. This separate check is not included in the table above.

Optionally capture just this test port while the client runs:

```bash
sudo tcpdump -i lo -nn -s 0 -U --immediate-mode \
  -w tcp-nodelay.pcap 'tcp port 18080'
```

This follow-up tested the native Crystal 1.22.2/Linux environment described above.
It did not retest another Crystal release or establish a universal default policy
for all platforms. It provides a concrete case for an upstream discussion about
the HTTP server's accepted-socket TCP_NODELAY setting.

## Alpine static and dynamic builds

### How the binaries were built

The initial static build used the existing external build script from the FUD
project directory:

```bash
/path/to/build_scripts/bin/crystal_build_amd64_binary \
  src/server.cr --release -o fud-static
```

That script runs a containerized Crystal build with `--static`. For the performance
comparison, every variant used the same FUD source with TCP_NODELAY enabled,
release optimization and the following explicit options:

```text
-Dstrict_multi_assign -Dno_number_autocast
-Duse_pcre2 -Dpreview_overload_order
--link-flags=-Wl,-L/app --link-flags=-s --link-flags=-no-pie
```

The static variant additionally used `--static`. The native dynamic and Alpine
dynamic variants did not. OpenSSL support was retained in every build; no
`-Dwithout_openssl` shortcut was used. The build script's extra libgit2/llhttp
dependencies are not FUD dependencies and do not automatically link into FUD.

The cached compiler image actually contained **Alpine 3.24.4**, Crystal
**1.22.3 `[3462c0774]`**, LLVM **22.1.3**, musl **1.2.6-r3**, OpenSSL **3.5.9**
and Boehm GC **8.2.12**. It was not Alpine 3.25. The host compiler and libraries
were different, as listed above. Consequently this is not a controlled test of
static linking alone, or of musl alone.

Four configurations were tested:

| Label | Linkage | Execution environment |
| --- | --- | --- |
| Native glibc | Dynamic | Host |
| Alpine dynamic | Dynamic | Alpine container, host network |
| Alpine static/container | Static | Same Alpine container, host network |
| Alpine static/host | Same static binary | Directly on the glibc host |

Container tests shared the data directory, compiler image and CPU affinity. There
was no published-port NAT or rootless user-space forwarding. Static binaries were
verified with `file` and `readelf -d`: statically linked, no dynamic section.
The static build also passed upload/download/HEAD/single-Range smoke tests and
the then-current 88-example suite directly on the host.

### Main matrix: three-round medians

| Workers | Workload | Native glibc | Alpine dynamic | Alpine static/container | Alpine static/host |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | 8 KiB download, requests/s | 31,957 | 27,530 | 28,036 | 37,959 |
| 1 | 435 KiB download, MiB/s | 2,589 | 2,526 | 2,517 | 2,533 |
| 1 | Near-5 MiB download, MiB/s | 2,664 | 2,667 | 2,677 | 2,657 |
| 1 | 435 KiB upload, MiB/s | 669 | 535 | 565 | 596 |
| 1 | Near-5 MiB upload, MiB/s | 984 | 798 | 789 | 790 |
| 4 | 8 KiB download, requests/s | 64,917 | 5,457 | 13,058 | 6,513 |
| 4 | 435 KiB download, MiB/s | 9,744 | 6,580 | 6,659 | 6,906 |
| 4 | Near-5 MiB download, MiB/s | 10,224 | 9,204 | 10,141 | 9,957 |
| 4 | 435 KiB upload, MiB/s | 722 | 550 | 543 | 550 |
| 4 | Near-5 MiB upload, MiB/s | 1,599 | 1,074 | 966 | 951 |

All 120 cases completed without errors. The 4,800 uploaded files were counted,
with first/last hashes checked per batch. Four-worker medium-image downloads
were approximately **29-32% slower** than native; medium-image uploads about
**24-25% slower**; near-limit uploads about **33-41% slower**.

Comparing only the same Alpine environment, static vs dynamic changed medium
downloads by about +1%, near-limit downloads +10%, medium uploads -1% and
near-limit uploads -10%. There was no consistent, large static-only penalty.

### The largest regression: multiple workers, small files

The 8 KiB result was retested with **only one server running at a time**:
four workers, 32 connections, two seconds of warmup, an idle check, then eight
seconds of measurement. Three rounds used a rotating order; all had zero errors.

| Build/run configuration | Median requests/s | Slower than native | Median p99 | Server CPU |
| --- | ---: | ---: | ---: | ---: |
| Native glibc | 75,289 | Reference | 1.55 ms | 245.6% |
| Alpine dynamic | 9,210 | 87.8% | 13.87 ms | 35.2% |
| Alpine static/container | 10,392 | 86.2% | 13.71 ms | 37.4% |
| Alpine static/host | 6,279 | 91.7% | 15.53 ms | 31.1% |

CPU uses 100% for one fully busy logical CPU. Idle usage was normally 0%,
occasionally about 1%. The low busy CPU in the Alpine cases suggests waiting,
but is not sufficient to identify which subsystem is responsible.

The regression therefore reproduced beyond the short matrix, affected both Alpine
linkage modes, and persisted when the static binary ran outside a container.
Alpine small-file throughput also declined when going from one to four workers.
The cause has **not** been isolated to Crystal, its scheduler, LLVM, libc, GC or
container execution. Toolchain/standard-library versions and distribution library
build settings still need controlled isolation.

Stripped native/Alpine dynamic binaries were approximately 1.4 MiB; the static
binary was 7.1 MiB. Dynamic sizes exclude shared libraries. Static deployment
works functionally, but performance equivalence has not been established.

## Reproduce without the original images

The exact images are not required to investigate the small-file regression.
The following Linux setup generates an 8 KiB file and two valid PNG images using
only Python's standard library. They are similar-sized substitute fixtures, not
the original WebP/JPEG, so their results should not be expected to match exactly.
Use a disposable directory, never a production data volume.

### 1. Build and generate inputs

From the FUD repository root, with Crystal, Python 3.9+, curl and wrk installed:

```bash
mkdir -p bin
crystal build src/server.cr --release -o bin/fud-native
crystal build scripts/benchmark.cr --release -o bin/benchmark

export BENCH_DIR="$HOME/Codex/fud-benchmark"
mkdir -p "$BENCH_DIR/data/files"

python3 - <<'PY'
import os, random, struct, zlib
from pathlib import Path

root = Path(os.environ['BENCH_DIR']) / 'data' / 'files'
rng = random.Random(20261230)
(root / 'small.bin').write_bytes(rng.randbytes(8192))

def chunk(kind, data):
    checksum = zlib.crc32(kind + data) & 0xffffffff
    return struct.pack('!I', len(data)) + kind + data + struct.pack('!I', checksum)

for name, width, height in [('medium.png', 384, 384), ('near.png', 1320, 1320)]:
    pixels = b''.join(b'\0' + rng.randbytes(width * 3) for _ in range(height))
    header = struct.pack('!IIBBBBB', width, height, 8, 2, 0, 0, 0)
    png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header)
    png += chunk(b'IDAT', zlib.compress(pixels, 1)) + chunk(b'IEND', b'')
    assert len(png) < 5 * 1024 * 1024
    (root / name).write_bytes(png)
    print(name, len(png), 'bytes')
PY
```

This generator was checked locally: it produced 442,950-byte and 5,230,173-byte
PNGs. Both uploaded with `201`, downloaded with `200`, and matched SHA-256.
The standalone Alpine recipe below has not been rerun as part of this
documentation change; the recorded Alpine numbers are from the original builder.

### 2. Start one server and measure

On a host with enough CPUs, run this in one terminal. Adjust affinity for your
machine; use `WORKERS=1` and `taskset -c 0` for the single-worker comparison.

```bash
LOG_LEVEL=none WORKERS=4 HOST=127.0.0.1 PORT=18080 \
  STORAGE_DIR="$BENCH_DIR/data" \
  taskset -c 0-3 bin/fud-native
```

In another terminal:

```bash
export BENCH_DIR="$HOME/Codex/fud-benchmark"
url=http://127.0.0.1:18080

# Warm up; then repeat the measured run three times.
taskset -c 4-7 wrk -t4 -c32 -d2s "$url/files/small.bin"
for round in 1 2 3; do
  taskset -c 4-7 wrk -t4 -c32 -d8s --latency --timeout 5s \
    -H 'Accept-Encoding: identity' "$url/files/small.bin" \
    | tee "$BENCH_DIR/small-$round.log"
done

# Repeat with /files/medium.png and /files/near.png.
# Verify a full response independently of wrk:
curl -fsS "$url/files/medium.png" -o "$BENCH_DIR/downloaded.png"
cmp "$BENCH_DIR/data/files/medium.png" "$BENCH_DIR/downloaded.png"

# The project client additionally reports p95/p99 and supports mixed traffic.
CONCURRENCY=4 REQUESTS=1000 taskset -c 4-7 bin/benchmark \
  "$url" /files/medium.png "$BENCH_DIR/data/files/medium.png"
```

The last command performs 20% uploads, not the upload-only workload in the tables.
It permanently saves uploaded files. It does not compute per-operation latency
distributions, CPU usage or peak RSS. Do not compare its mixed p99 directly with
wrk's pure-download p99. Stop the server before changing binaries or workers.

For a known-length single-file upload with timing:

```bash
curl -sS -H 'Expect:' -F "file=@$BENCH_DIR/data/files/medium.png" \
  -w '\nstatus=%{http_code} total_seconds=%{time_total}\n' \
  "$url/upload"
```

For independent upload load, use curl's `--parallel --parallel-max 4`, with
`--next` separating complete transfer options for each request. Preserve each
response, check `201`, verify its returned file URL and hash, and calculate
percentiles from per-transfer `time_total`; a single upload is not a benchmark.

### 3. Build Alpine static and dynamic variants

The original build used an external project-specific script, but FUD itself does
not need that script, libgit2 or llhttp. The following standalone recipe builds
both modes with one Alpine toolchain. It is a reproduction recipe, not the exact
historical builder image. Record all actual versions: `1-alpine` is a moving tag,
and newly installed packages may differ from those tested above.

```bash
podman build -t fud-bench-builder -f - . <<'DOCKERFILE'
FROM docker.io/crystallang/crystal:1-alpine
RUN apk add --no-cache gc-static pcre2-static openssl-libs-static zlib-static gmp-static
WORKDIR /app
DOCKERFILE

podman run --rm --entrypoint sh fud-bench-builder -c \
  'cat /etc/alpine-release; crystal --version; apk info -v musl gc libssl3'

podman run --rm --entrypoint sh -v "$PWD:/app" fud-bench-builder -ec '
  crystal build src/server.cr --release --static \
    -Dstrict_multi_assign -Dno_number_autocast \
    -Duse_pcre2 -Dpreview_overload_order \
    --link-flags=-Wl,-L/app --link-flags=-s --link-flags=-no-pie \
    -o bin/fud-alpine-static
  crystal build src/server.cr --release \
    -Dstrict_multi_assign -Dno_number_autocast \
    -Duse_pcre2 -Dpreview_overload_order \
    --link-flags=-Wl,-L/app --link-flags=-s --link-flags=-no-pie \
    -o bin/fud-alpine-dynamic
'

file bin/fud-alpine-static
readelf -d bin/fud-alpine-static
```

For a tightly aligned native control, rebuild it with the same explicit flags
above, without `--static`. Build the benchmark client on the host and keep the
same client binary throughout; do not change both client and server toolchains.

The static binary can run directly on the Linux host using the startup command
above, replacing `bin/fud-native` with `bin/fud-alpine-static`. Run the dynamic
Alpine binary in its builder container, using host networking and the same data:

```bash
podman run --rm --network=host --entrypoint sh \
  -v "$PWD:/app:ro" -v "$BENCH_DIR/data:/data" \
  -e LOG_LEVEL=none -e WORKERS=4 -e HOST=127.0.0.1 -e PORT=18080 \
  -e STORAGE_DIR=/data fud-bench-builder \
  -c 'exec /app/bin/fud-alpine-dynamic'
```

Apply the same server CPU affinity to container runs. The historical tests used
a small static launcher calling `sched_setaffinity` inside the container because
rootless cpuset delegation was unavailable; `--cpuset-cpus` is suitable only if
your runtime actually supports it. The container command above alone does not
pin CPUs and is therefore only a functional/minimal reproduction setup.
Also test the static binary inside the same container by replacing its filename.

Run only one server during the isolated small-file comparison. Repeat the warmup
and three measured rounds for every build, with `WORKERS=1` and `WORKERS=4`.
Record requests/s, p99, errors and server CPU rather than throughput alone.
Do not benchmark while another build is consuming the same CPUs.

## Interpretation and remaining work

FUD's simple streaming design is competitive in these tests, and TCP_NODELAY was
an important practical improvement. It is not uniformly faster than other tools.
The Alpine multi-worker small-file regression is reproducible and still needs
investigation; static linking alone does not explain it.

Downloads were page-cache hot, uploads did not call fsync before replying,
and no public network, TLS, browser, reverse-proxy chain or ARM64/Pi was tested.
Results do not establish durable disk-write throughput or production capacity.
CPU/RSS were sampled through `/proc`; RSS is not a strict peak-memory measurement
and summed worker RSS can double-count shared pages. The original optimized FUD
runs generally used about 20-30 MiB sampled RSS.

All recorded figures come from local experiments, not numbers copied from other
machines. A useful follow-up is to hold the compiler, standard-library revision,
LLVM and runtime-library build settings constant before attributing the Alpine
regression to any specific component.
