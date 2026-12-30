# Tracing FUD's Alpine multi-worker slowdown to Boehm GC feature detection

Date: December 31, 2026

Upstream report, including a standalone C reproducer: [bdwgc/bdwgc #1037](https://github.com/bdwgc/bdwgc/issues/1037).

Original application benchmark discussion: [FUD on the Crystal forum](https://forum.crystal-lang.org/t/fud-a-minimal-high-performance-file-server-alpine-builds-up-to-92-slower-in-multi-worker-tests/9731).

## Summary

FUD is a small Crystal file upload/download server. Earlier benchmarks showed a severe regression for Alpine-built binaries when serving small files with multiple workers. Static linking initially looked suspicious, but Alpine dynamic builds also suffered, while large-file downloads scaled much better.

The investigation traced the severe small-file slowdown to Boehm GC's Linux clock feature detection. GC 8.2.12 checks a glibc-private macro that musl does not define. Consequently, the musl build misses an optimized thread-acknowledgement waiting path and falls back to polling with 3 ms sleeps. Stopping and restarting threads can each incur such a wait.

Three observations support this conclusion:

1. A plain C/pthreads allocation test reproduces the delay without Crystal, its Fiber scheduler, or LLVM-generated application code.
2. Rebuilding the same GC release without changing its source does not resolve the FUD regression.
3. Changing only the feature-detection condition, with the same Alpine toolchain and FUD source, restores throughput from approximately 6,024 to 75,022 requests/s. The native glibc build reaches approximately 74,912 requests/s in the same test.

This explains the severe 8 KiB/multi-worker regression. It does not establish that every previously observed upload or larger-file difference has the same cause.

## 1. Starting observations and competing hypotheses

The original results did not resemble a uniform penalty from static linking or slower bulk memory copying:

- Alpine dynamic builds were also affected.
- An Alpine static binary running directly on the host was still affected, so container networking was not a sufficient explanation.
- Increasing workers severely reduced small-file throughput, whereas large-file downloads scaled much more normally.
- Low throughput coincided with low CPU utilization, suggesting waiting rather than simply more CPU work per byte.

The initial candidates were Crystal's parallel execution context, GC synchronization, libc synchronization behavior, file-I/O/runtime interactions, and differences between LLVM and other build components. These were hypotheses, not diagnoses.

The investigation also checked whether the client and server accidentally shared the same CPU budget. The existing scripts assigned them separate cores, but the new runs additionally recorded actual per-thread affinity and cgroup settings rather than relying only on the intended configuration.

## 2. Controlled environment

| Component | Native build | Alpine build |
| --- | --- | --- |
| Architecture | AMD64 | AMD64 |
| Crystal | 1.22.2 | 1.22.3 |
| LLVM | 23.1.7 | 22.1.3 |
| libc | glibc 2.44 | musl 1.2.6 |
| Boehm GC | 8.2.12 | 8.2.12 |
| Linkage in the main follow-up comparison | Dynamic | Static |

The Alpine environment was Alpine 3.24.4. Both binaries ran on the same host kernel. The native and Alpine toolchains were not identical, which is why the later same-Alpine-toolchain GC comparison was important.

For the main follow-up benchmark:

- Server threads were pinned to physical cores 0-3; the client used separate physical cores 4-7, not their SMT siblings.
- Recorded server-thread affinity matched that assignment. Accessible cgroup ancestors had no finite CPU quota, and no CPU throttling was observed.
- The workload used an 8 KiB file and 32 concurrent connections over loopback.
- TCP_NODELAY was enabled, and HTTP/socket user-space buffering remained enabled.
- Application request logging was disabled. File data was in the page cache.
- Profiling runs were separate from the normal throughput measurements.

This is not a measurement of public-network, cold-disk, or TLS performance.

## 3. Narrowing the application path

Short diagnostic runs compared a fixed short response, a preallocated 8 KiB memory response, ordinary standard-library file serving, full FUD, and file copying with an explicit length limit.

The file-read path became important. FUD intentionally limits the copy to the declared file size:

```crystal
IO.copy(file, context.response, size)
```

For an 8 KiB file, the requested read is smaller than Crystal's direct-read threshold. The File therefore enters its buffered-read path:

```text
bounded IO.copy
  -> File.read
  -> fill_buffer
  -> in_buffer
  -> allocate a 32 KiB GC-managed buffer
```

Crystal's default buffer is 32 KiB, with a direct-read threshold at half that size. Opening a new File for each request therefore makes this workload allocate a 32 KiB read buffer per request. In the tested unbounded-copy path, the larger requested slice bypasses that same allocation.

This does not mean bounded copying is incorrect or should be removed. The length limit protects against sending more bytes than the response declares if a file changes during transfer. It simply exposed a GC-sensitive workload that the unbounded path did not trigger as frequently.

## 4. Profiling and diagnostic controls

Separate native and Alpine runs used `perf stat`, `perf record`, short `strace` captures, and GDB thread backtraces.

The Alpine backtraces included GC allocation and synchronization around the 32 KiB File buffer. Syscall traces showed repeated 3 ms sleeps. These were distinguished from the runtime monitor's separate 10 ms sleeps.

The native perf recording lost 11 samples. The profiles were used to locate relevant paths, not as an exact quantitative attribution of all execution time. In particular, CPU sampling alone cannot explain time spent asleep.

Additional controls changed one behavior at a time:

- An experimental wrapper disabled only File read buffering, preserving the bounded copy, EOF checking, and HTTP/socket buffering. Throughput improved substantially.
- A short `GC.disable` experiment also restored throughput.
- Other diagnostic runs changed the GC marker-thread count.

These controls comprised 30 fixed-request runs, totaling 120,000 requests with zero reported errors. Each GC-disabled run was limited to 4,000 requests and guarded by an external 512 MiB RSS limit; observed peak RSS was approximately 146 MiB.

The fixed-request client imposed a throughput ceiling, so these runs were diagnostic controls, not peak-performance rankings. Disabling GC was not proposed as a production solution. GC allocation still has synchronization costs even when collection is disabled.

## 5. Removing Crystal from the reproducer

A standalone C program used pthreads and `GC_malloc_atomic`, starting the worker threads before timing allocations. Each run performed 20,000 allocations with a 512 MiB heap limit. The following are medians of three runs for 32 KiB allocations:

| Environment | Threads | Total time, seconds | Total time / collection count, ms |
| --- | ---: | ---: | ---: |
| glibc, original GC | 1 | 0.520 | 0.113 |
| glibc, original GC | 2 | 0.287 | 0.115 |
| glibc, original GC | 4 | 0.305 | 0.123 |
| musl, original GC | 1 | 24.516 | 6.130 |
| musl, original GC | 2 | 15.049 | 6.195 |
| musl, original GC | 4 | 17.930 | 6.183 |

The last column includes allocation work; it is not a direct measurement of individual stop-the-world pauses. Nevertheless, the approximately 6 ms pattern, together with the 3 ms syscall traces, provided a useful lead.

This test has no Crystal HTTP server, Fiber scheduler, multipart parser, or LLVM-generated application code. It is an allocation stress test, not an HTTP benchmark or a general comparison between languages.

## 6. Source-level explanation

In GC 8.2.12, `include/private/gc_priv.h` uses the following condition for the relevant Linux/Cygwin clock support:

```c
((defined(LINUX) && defined(__USE_POSIX199309)) || defined(CYGWIN32))
    && defined(_POSIX_TIMERS)
```

`__USE_POSIX199309` is a glibc-private macro. musl provides the clock interfaces but does not define that macro, so this GC build does not define `HAVE_CLOCK_GETTIME` through this condition.

In `pthread_stop_world.c`, that feature controls the optimized semaphore timed-wait path in `resend_lost_signals_retry`. Without it, the code falls back to polling with:

```c
GC_usleep(WAIT_UNIT);
```

Here `WAIT_UNIT` is 3,000 microseconds. Both thread suspension and resumption can encounter the wait, making approximately 6 ms of extra delay per collection plausible and consistent with the measurements.

This optimization was introduced explicitly to avoid such delays: [Avoid initial 3ms pause on world stop/start with GC_retry_signals](https://github.com/bdwgc/bdwgc/commit/ce05033c1dc3101b5b5d5faf6e9287cec1c36210). The tested musl build was missing that optimized path.

The same dependency on the glibc-private macro was still present when inspecting [master at 4e85a03](https://github.com/bdwgc/bdwgc/blob/4e85a035d58d16a3050a05623698c8816bc26bae/include/private/gcconfig.h#L3689-L3692). That was a source inspection only: the complete performance experiment used 8.2.12, not a master build.

## 7. Same-toolchain GC rebuilds

To distinguish a source fix from unrelated packaging or rebuild effects, two libraries were built from the same official GC 8.2.12 release tarball in the same Alpine environment:

1. Completely unmodified source.
2. The same source, with only this condition changed:

```diff
-      || (((defined(LINUX) && defined(__USE_POSIX199309)) \
-           || defined(CYGWIN32)) && defined(_POSIX_TIMERS))
+      || ((defined(LINUX) || defined(CYGWIN32)) && defined(_POSIX_TIMERS))
```

Both used `CFLAGS='-Os -g'` and `--enable-static --disable-shared --enable-cplusplus`. The release tarball's SHA-512 matched Alpine's APKBUILD:

```text
af175b33f85b4ba9ea5d5fd4f62e96bfafb1582a5159b6c1798bac48893969f2988e95a05666635b6dee9761bdeedbd1d7212cad5fd272a3a07daf4ec2ea5cc4
```

Using four threads and 4,000 allocations of 32 KiB, the parameterized C test took a median of 3.580 seconds with the unmodified rebuild and 0.0627 seconds with the patched rebuild, approximately a 57-fold difference. Collection counts were similar: 577-582 versus 576-586.

A separate, smaller traced run recorded 80 occurrences of 3 ms sleeps with the original library and none with the patched one. Tracing distorts timing, so the traced execution times were not used to calculate the speedup.

The condition change is an experimental Linux/musl patch, not a proposed universal portability fix. An upstream implementation must preserve correct feature-test behavior and declaration visibility, including strict C compilation modes.

## 8. Main FUD validation

FUD was rebuilt twice with `--release --static`, using the same Alpine Crystal compiler, LLVM version, application source, and build flags. Only the GC archive search directory changed.

The comparison included the native glibc binary and the original Alpine package build as additional controls. Four variants were run in rotated/reversed order over three rounds, each with 5 seconds of warmup and 20 seconds of measurement.

| Build | Requests/s | p99, ms | Server CPU utilization |
| --- | ---: | ---: | ---: |
| Native glibc dynamic | 74,911.98 | 1.57 | 245.14% |
| Alpine, packaged GC | 7,148.02 | 13.98 | 30.05% |
| Alpine, unmodified GC rebuilt from source | 6,023.66 | 14.09 | 28.07% |
| Alpine, only GC feature detection changed | 75,021.88 | 1.69 | 240.89% |

Each column is the median of its three run-level values. CPU utilization of 100% represents one logical core. The p99 values are medians of the per-run client statistics, not percentiles recomputed from all requests combined.

The 12 measured runs completed 10,551,502 requests with zero client-reported errors, excluding warmup requests. Raw client output, JSON results, RSS/thread samples, startup logs, and cgroup records were retained.

The unmodified rebuild remaining slow is an important control: rebuilding GC alone was not sufficient. Changing the detection condition restored both CPU utilization and throughput without changing musl, LLVM, Crystal, static linkage, or FUD's file-length protections.

## 9. Four processes versus four workers

The original, unpatched binaries were also tested as four independent processes, each with `WORKERS=1` and its own server core. Four separate clients used eight connections each, keeping total concurrency at 32.

Each of three rounds used 5 seconds of warmup and 10 seconds of measurement. Median aggregate throughput was:

| Environment | Four single-worker processes, aggregate requests/s |
| --- | ---: |
| glibc | 172,318.71 |
| Alpine/musl, unpatched GC | 151,587.81 |

This is a viable workaround for this workload, but it changes process-local GC and runtime state as well as thread interaction. It is not proof that Crystal's scheduler is at fault, nor is it equivalent to a single four-worker process. Per-process p99 values were retained; they were not averaged into a fictitious aggregate p99.

No multi-process architecture was added to FUD.

## 10. Worker scaling after the GC change

A separate short check kept four server cores and 32 connections fixed, using 3 seconds of warmup and 8 seconds of measurement for each worker count:

| Workers | Requests/s |
| --- | ---: |
| 1 | 35,895.11 |
| 2 | 45,450.12 |
| 4 | 84,957.59 |

All three runs reported zero errors. These are single short runs, not a three-round scaling study, and should not be substituted for the main comparison. They show that the severe negative scaling did not recur in this check.

The originally considered full unpatched 1/2/3/4/8-worker matrix was not completed. Nor was there a benchmark of explicitly prestarting Crystal schedulers. Once the investigation reached GC and a same-toolchain source change reproduced the recovery, verifying that causal link took priority.

## 11. What this says about the initial hypotheses

### Crystal parallel runtime

[Crystal #16719](https://github.com/crystal-lang/crystal/pull/16719) introduces adaptive scaling of the parallel execution context, not process prestarting. Both tested environments include it. Warmup followed by sustained measurement also makes a purely cold-start explanation insufficient.

The plain C reproducer and the GC-only comparison demonstrate that the severe regression does not require a bug in that Crystal change. Parallel execution still exposes GC coordination behavior; this does not rule out every other runtime performance issue. No historical Crystal-version bisection was performed.

### Different LLVM versions

LLVM versions were an initial confounding variable. However, the repaired Alpine build kept LLVM 22.1.3 and Crystal 1.22.3 unchanged and recovered to native throughput in this workload. A different LLVM version is therefore not necessary to explain the severe regression.

That does not establish that LLVM has no effect on other workloads, particularly the remaining upload differences.

### glibc versus musl

The result is not evidence that musl's `memcpy` or allocator is generally too slow. A GC feature check depended on a glibc implementation detail, selecting a substantially slower fallback on musl. The same musl environment recovered after changing that check.

## 12. Functional checks and remaining limits

After all timed benchmarks finished, the benchmark snapshot's application tests were compiled against the experimental GC as an Alpine release/static executable and run directly on the host:

```text
88 examples, 0 failures, 0 errors, 0 pending
Finished in approximately 319 ms
```

This is the snapshot's suite, not a claim about every test on current FUD master. GC's complete `make check` suite and other operating systems were not tested. The experimental library has not been installed as the system GC or adopted as a production release.

At the time of the initial report, uploads, 435 KiB downloads, and near-5 MiB transfers had not been rerun through the paired-GC comparison. The follow-up measurements are now documented in Section 14; they confirm that some differences remain and should not all be attributed to this GC issue.

No production FUD source, installed system library, or production build script was changed during this investigation. The work used separate experimental source trees and binaries.

## 13. Reproduction and evidence

The [upstream issue](https://github.com/bdwgc/bdwgc/issues/1037) contains a self-contained C reproducer. On Alpine:

```sh
apk add build-base gc-dev gc-static
cc -O2 -static repro.c -lgc -lpthread -ldl -o repro
./repro
```

The shorter issue reproducer was compiled and rerun before submission. Its three runs are separate from the parameterized experiment above:

| Run | Original GC: seconds / collections | Patched GC: seconds / collections |
| --- | ---: | ---: |
| 1 | 1.904081 / 309 | 0.060500 / 576 |
| 2 | 3.509588 / 568 | 0.032644 / 305 |
| 3 | 3.609573 / 582 | 0.053281 / 509 |

Collection counts vary, but the original still spends approximately 6.2 ms per collection when dividing total runtime by collection count, versus approximately 0.11 ms for the patched build. Again, that ratio includes allocation work and is not a direct pause measurement.

Local evidence is retained under `~/Codex/FUD/benchmark-2026-12-30/alpine-runtime/`:

| Evidence | Files |
| --- | --- |
| Screening and path isolation | `experiment.py`, `mini.cr`, `summary.jsonl` |
| Profiles and thread stacks | `profile.py`, `profile-*` |
| File-buffer and GC controls | `gc_fud.cr`, `controls.py`, `controls-results.json` |
| Initial C allocation tests | `gc_alloc.c`, `gc-c-results.json` |
| GC source change and builds | `gc-feature-detection.patch`, `build_gc.sh`, `build_gc_binaries.sh` |
| Paired-library C verification | `gc-rebuild-c-results.json`, `gc-rebuild-c-*.strace` |
| Main FUD comparison | `gc_verify.py`, `gc-rebuild-fud-results.json` |
| Multi-process comparison | `multiprocess.log`, corresponding per-run JSON |
| Short repaired-worker gradient | `repaired_gradient.py`, `gc-repaired-gradient.json` |
| Application regression tests | `spec-gc-patched.log` |

The issue body, simplified C reproducer, and its output are retained separately under `~/Codex/GC/musl-timed-wait-2026-12-31/` alongside this report.

The local experiment runners depend on the archived fixtures and binaries; they are evidence artifacts, not a standalone public benchmark package. The C program in the issue is the independent public reproducer. Re-running local scripts overwrites same-named outputs, so existing results should be archived first. Profiling requires appropriate local permissions and should not run concurrently with timed benchmarks.

## Conclusion

The severe small-file/multi-worker regression was traced to a GC portability check that made the musl build miss an existing wait optimization. A standalone C reproducer, source-level explanation, syscall evidence, unmodified-rebuild control, and GC-only FUD rebuild all support the same explanation.

The appropriate next step is a portable upstream GC fix, rather than removing FUD's correctness checks, disabling collection, blaming static linkage, or replacing Crystal's HTTP stack.


## 14. Follow-up: uploads and larger downloads with the patched GC

The first investigation limited its causal validation to the severe 8 KiB/multi-worker slowdown. Additional tests were completed later on December 31, superseding the earlier statements that uploads and larger downloads had not yet been retested.

### Method

The comparison used the same three binaries: native glibc, Alpine with an unmodified source rebuild of GC, and Alpine with only the clock detection condition changed. No application code or production build scripts changed.

Fixtures were unchanged: 8,192 bytes, a 445,718-byte WebP, and a 5,237,088-byte JPEG, just below the 5 MiB upload limit. Storage was on Btrfs. WORKERS=1 used server CPU 0; WORKERS=4 used CPUs 0-3. Clients used CPUs 4-7. Variant order was rotated between three rounds.

- Downloads used 32 connections, 1 second of warmup per fixture, and 3 seconds of measurement per round, matching the short duration of the original transfer matrix. These are shorter runs than the earlier 20-second GC validation.
- Uploads used four concurrent curl transfers, with TCP_NODELAY enabled. The first matrix used the original 160 WebP/40 JPEG requests per batch. Because some batches finished in less than 0.1 seconds, a separate three-round comparison increased them to 1,600 WebP/160 JPEG requests, preceded by 16 warmup uploads. These are fixed-count batches, not sustained 20-second upload tests.
- Every uploaded file was checked against the source SHA-256 and response size. Tests used isolated storage directories; uploads were removed after verification, and the directories were removed after their servers stopped.

### Download results

Three-round median throughput, MiB/s. These figures are from the short transfer matrix, not a rerun of the earlier long benchmark.

| File | Workers | glibc | Original GC | Patched GC | Patched vs original |
| --- | ---: | ---: | ---: | ---: | ---: |
| 8 KiB | 4 | 570.4 | 80.0 | 545.8 | +582.4% |
| 435 KiB WebP | 1 | 2,815.6 | 2,803.6 | 2,766.1 | -1.3% |
| 435 KiB WebP | 4 | 10,276.6 | 7,538.6 | 9,283.9 | +23.2% |
| Near-5 MiB JPEG | 1 | 3,157.7 | 3,156.4 | 2,971.5 | -5.9% |
| Near-5 MiB JPEG | 4 | 11,978.7 | 11,424.8 | 11,422.4 | approximately unchanged |

The severe four-worker small-file problem remains clearly resolved. The four-worker WebP case also improves, but remains approximately 9.7% below glibc. The larger JPEG download shows little four-worker benefit because the original build was already much closer to glibc.

The single-worker JPEG's short-run median is lower with the patch. This has not been established as a reproducible regression through longer targeted tests; the patch should not be described as universally performance-neutral or faster.

### Targeted single-core small-file check

The short matrix initially showed lower single-core small-file throughput with the patch. Rather than treating that short result as conclusive, an additional comparison used 5 seconds of warmup and 10 seconds of measurement, three rounds:

| Build | Median requests/s | Median per-run p99 |
| --- | ---: | ---: |
| glibc | 41,886.42 | 1.17 ms |
| Original GC | 32,395.67 | 6.25 ms |
| Patched GC | 40,372.10 | 1.18 ms |

The earlier throughput regression did not reproduce consistently. Original GC ranged from 31,915 to 42,799 requests/s, and patched GC from 33,820 to 43,758. The medians favor the patch, but the overlap is a reason not to claim a uniform single-core throughput gain. The tail-latency improvement was also recorded.

### Larger upload batches

This table uses the separate 1,600-WebP/160-JPEG batches, not the very short batches in the first matrix. Values are three-round medians in MiB/s.

| File | Workers | glibc | Original GC | Patched GC | Patched vs original | Patched vs glibc |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 435 KiB WebP | 1 | 828.7 | 713.6 | 715.1 | +0.2% | -13.7% |
| 435 KiB WebP | 4 | 1,011.3 | 588.4 | 1,188.9 | +102.1% | +17.6% |
| Near-5 MiB JPEG | 1 | 1,131.2 | 911.4 | 899.3 | -1.3% | -20.5% |
| Near-5 MiB JPEG | 4 | 1,953.5 | 1,382.1 | 1,539.8 | +11.4% | -21.2% |

For four-worker WebP upload, median p99 fell from 8.29 to 3.14 ms. Single-worker upload throughput barely changed, leaving differences that this GC fix does not explain.

Four-worker JPEG upload had noticeable run-to-run variation: glibc ranged from 1,345 to 2,129 MiB/s and the patched build from 1,406 to 1,716 MiB/s. The 21.2% gap is the difference between the medians in this experiment, not a universal penalty or a diagnosis of the remaining cause.

### Verification and evidence

The short matrix contained 90 measured cases, the larger upload batches 36, and the single-core check nine. Together they completed 7,010,819 measured requests with zero reported errors, excluding warmup. All 35,280 measured uploads were saved and verified; warmup uploads were verified separately.

Additional artifacts under the same local `alpine-runtime/` directory:

| Experiment | Runner | Results |
| --- | --- | --- |
| Full short transfer matrix | `transfer_matrix.py` | `gc-transfer-matrix/results.json`, `gc-transfer-matrix/summary.json` |
| Larger upload batches | `upload_gc_batches.py` | `gc-upload-batches/results.json` |
| Single-core follow-up | `single_core_gc_check.py` | `gc-single-core-check/results.json` |

Per-run startup records, client output, download telemetry, and upload response JSON were retained alongside these results. Test servers were stopped and their temporary upload storage directories removed.

**Updated conclusion:** the GC patch fixes the severe multi-worker small-file problem and benefits some other workloads. It does not remove every Alpine/glibc difference, nor has it been shown to improve every configuration. In particular, single-worker upload differences remain. Those require a separate investigation rather than being attributed to this GC bug.
