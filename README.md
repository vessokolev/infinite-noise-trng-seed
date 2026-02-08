# Infinite Noise True Random Number Generator as Entropy Seed Source on RHEL 10 / Rocky Linux 10

Date: 08 February 2026

This document describes how to use the [Infinite Noise TRNG (True Random Number Generator) USB token](https://leetronics.de/en/shop/infinite-noise-trng/) manufactured by [Leetronics](https://leetronics.de/en/) on [Red Hat Enterprise Linux 10](https://www.redhat.com/en/technologies/linux-platforms/enterprise-linux-10) and its derivatives ([Rocky Linux 10](https://rockylinux.org/download)), including how to compile and install the software so that the TRNG is used automatically *after every reboot*.

---

## Table of contents

1. [Overview](#1-overview)
   - [1.1 Terms used in this document](#11-terms-used-in-this-document)
   - [1.2 Hardware, software, and role of the TRNG](#12-hardware-software-and-role-of-the-trng)
2. [Kernel entropy pool and role of the TRNG](#2-kernel-entropy-pool-and-role-of-the-trng)
3. [Prerequisites (RHEL 10 / Rocky Linux 10)](#3-prerequisites-rhel-10--rocky-linux-10)
4. [Install build dependencies](#4-install-build-dependencies)
5. [Compile and install the software](#5-compile-and-install-the-software)
6. [Deploy udev and systemd (after make install)](#6-deploy-udev-and-systemd-after-make-install)
7. [Startup order: run before entropy-dependent services](#7-startup-order-run-before-entropy-dependent-services)
8. [Persistence after reboot](#8-persistence-after-reboot)
9. [Verify that the TRNG is in use](#9-verify-that-the-trng-is-in-use)
   - [9.1 Verifying that the TRNG feeds `/dev/random`](#91-verifying-that-the-trng-feeds-devrandom)
   - [9.2 Other useful checks](#92-other-useful-checks)
10. [Optional configuration](#10-optional-configuration)
11. [Manual usage (without daemon)](#11-manual-usage-without-daemon)
12. [Troubleshooting](#12-troubleshooting)
13. [Summary checklist](#13-summary-checklist)
14. [Licence](#14-licence)

---

## 1. Overview

### 1.1 Terms used in this document

- TRNG — True Random Number Generator. A hardware or process that yields random numbers from a physical source (e.g. electronic noise), as opposed to a purely algorithmic (software) RNG. In this guide, “the TRNG” is the Infinite Noise USB token.
- Entropy — In this context, unpredictable data that is used to seed or refresh a random number generator. The kernel maintains an estimate of how much entropy it believes the pool contains.
- Daemon — A long-running process in the background. Here, the infnoise daemon is the process that reads from the TRNG and feeds the kernel; it is started and managed by the systemd service `infnoise.service`.
- Kernel RNG / entropy pool — Linux keeps an internal pool of mixed entropy and produces a stream of random bytes from it. Applications that read `/dev/random` or call `getrandom()` receive output from this kernel RNG.
- Seed / entropy source — Data fed into the RNG to make its output unpredictable. In this setup the TRNG is used as an entropy source (seed) for the kernel RNG, not as the direct supplier of bytes to applications.

### 1.2 Hardware, software, and role of the TRNG

- Hardware:

   [Infinite Noise TRNG — USB key that provides hardware true random numbers](https://leetronics.de/en/shop/infinite-noise-trng/) (Modular Entropy Multiplier, ~0.86 bits entropy per bit, whitened with [Keccak/SHA3](https://keccak.team/keccak_specs_summary.html)).

- Manual:

   See the PDF manual [User Manual Infnite Noise TRNG.pdf](https://leetronics.de/en/shop/infinite-noise-trng/).

- Software:

   Download the latest version of the software stack at:
   
   [https://github.com/leetronics/infnoise/releases](https://github.com/leetronics/infnoise/releases)

   This guide uses version 0.3.3 for demonstration. That release includes the Linux driver and tools and provides a systemd service. That service feeds entropy into `/dev/random` so the kernel and applications use the TRNG after it is plugged in and the service is running.

- Upstream software README:

   See `infnoise-0.3.3/software/README.md`. This document only adds some enhancements on top of it.

After following this guide, plugging in the token and rebooting will result in the TRNG feeding entropy into the system automatically (no manual steps after install).

In this setup the TRNG is used as a seed (entropy source) for the kernel RNG, not as an on-demand random number generator. The systemd service runs the infnoise daemon, which feeds TRNG-derived entropy into the kernel pool; the kernel mixes it and produces the stream of bytes that applications read. So applications get output from the kernel RNG that is seeded (and continually refreshed) by the TRNG, not raw TRNG bytes on each request. For PKI key generation, tools (OpenSSL, GnuPG, `ssh-keygen`, etc.) use that kernel RNG by default, so the TRNG acts as a core entropy source for keys and certificates.

---

## 2. Kernel entropy pool and role of the TRNG

In this document the TRNG is used as a seed (entropy source) for the kernel RNG, not as an on-demand generator. The TRNG feeds entropy into the kernel pool; the kernel mixes it and produces the bytes that applications read. So the random numbers delivered to applications are output of the kernel RNG, seeded by the TRNG—not direct TRNG output on each request.

Linux keeps a single entropy pool inside the kernel. Random bytes that applications and the kernel use come from that pool. Two separate roles are involved: adding entropy into the pool (seeding), and reading (consuming) from it. The TRNG is only on the add side.

### 2.1 Adding entropy into the pool

- The kernel itself adds entropy from various internal sources: timing of interrupts, disk I/O, keyboard, and similar events. The kernel mixes these into the pool and keeps an internal estimate of how much “entropy” (unpredictability) it believes the pool contains.
- User-space programs can also add entropy. To do that, they open `/dev/random` and call the `RNDADDENTROPY` ioctl, passing a buffer of data and an entropy count. The kernel mixes that data into the pool and increases its entropy estimate. Only adding happens this way; the kernel never tells these programs when someone reads from the pool.
- The infnoise daemon is such a program. It opens the TRNG USB device, reads raw data from the hardware, whitens it (e.g. with Keccak), and periodically calls `RNDADDENTROPY` to push that data into the kernel pool. So the TRNG acts as a seed (entropy source) for the pool; it does not supply random bytes on demand. The kernel mixes this seed with other sources and with its own state to produce the stream that readers get. If the TRNG is the only active feeder (or the main one), the pool is largely seeded by TRNG-derived entropy.

### 2.2 Reading from the pool

- When a process reads from `/dev/random` or calls `getrandom()` (without `GRND_INSECURE`), the kernel takes bytes from the pool and gives them to the caller. Those bytes are output of the kernel’s mixing and expansion (the kernel RNG), not raw TRNG output. The path is entirely inside the kernel; no user-space process is involved. The kernel may block if it believes there is not enough entropy.
- When the pool is drained (e.g. with `dd if=/dev/random of=/dev/null`) or when OpenSSL or GnuPG generates a key, the kernel hands out bytes from the pool. The infnoise process is not notified and does not run more often; it keeps adding entropy on its own schedule (USB reads and periodic `RNDADDENTROPY`). Strace on the infnoise process therefore does not show extra activity when the pool is drained in parallel.

### 2.3 Summary

- Seed (add) side: kernel sources + user-space adders (e.g. infnoise via `RNDADDENTROPY`). The TRNG is used as a seed: it feeds entropy into the pool; it is not used as an on-demand RNG.
- Read side: kernel only. The kernel produces the stream of random bytes from the pool (mixing/expansion). Consumers (dd, OpenSSL, ssh-keygen, etc.) get that kernel RNG output, which is seeded (and refreshed) by the TRNG. The TRNG is not in the read path.

---

## 3. Prerequisites (RHEL 10 / Rocky Linux 10)

- Root or `sudo` access.
- The Infinite Noise TRNG USB device (FTDI VID=0403, PID=6015).
- Build tools and libraries for compiling the infnoise software (Section 4).

---

## 4. Install build dependencies

On RHEL 10 / Rocky Linux 10, the build requires *libftdi-devel*, which is provided by [EPEL](https://docs.fedoraproject.org/en-US/epel/), along with libusb-devel. Enable EPEL first:

```bash
sudo dnf install epel-release
sudo dnf config-manager --set-enabled crb
sudo dnf update
```

 Then install the corresponding development packages:

```bash
# EPEL is required for libftdi-devel (needed for the CMake build)
sudo dnf install -y gcc make libftdi-devel libusb-devel
```

On RHEL (not Rocky), if some packages are still missing, enable CodeReady Builder (CRB) and retry:

```bash
# RHEL 10 only – if needed for other build deps
sudo dnf install -y gcc make libftdi-devel libusb-devel
```

---

## 5. Compile and install the software

The install target puts the binary, udev rules, and systemd unit in place so the TRNG is used automatically when the device is present.

Role of the provided patches:

- `infnoise-cmake.patch` — Adds the CMake build (three `CMakeLists.txt` files) to the upstream tree. Upstream does not ship CMake. Apply once from the project root to a **vanilla** extract: `patch -p0 < infnoise-cmake.patch`. The directory must be named `infnoise-0.3.3` and must not already contain those files (do not apply over an already-patched tree).
- `libinfnoise.version.patch` — Removes the symbol `readRawData` from the shared library version script. Upstream lists `readRawData` in the script but that symbol does not exist in the code; when using clang with LTO and ld.lld, the linker fails on the mismatch. Apply from the project root before configuring if the shared library fails to link with clang + LTO.

Build with CMake:

CMake builds the daemon, static and shared library, tools (passgen, dice, entcheck, etc.), and libinfnoise examples. It handles LTO, Clang, and extra linker flags without patches.

After extracting the upstream archive, apply the CMake patch from the project root (only to a vanilla tree; see patch list above):

```bash
# From the project root (directory that contains infnoise-0.3.3)
patch -p0 < infnoise-cmake.patch
```

Then from `infnoise-0.3.3/software`:

```bash
cd infnoise-0.3.3/software
cmake -B build-linux -DCMAKE_BUILD_TYPE=Release
cmake --build build-linux
sudo cmake --install build-linux
```

- Build type is set explicitly to **Release** (optimised; default if omitted). For a debug build use `-DCMAKE_BUILD_TYPE=Debug`.
- Use Clang: `cmake -B build-linux -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang`
- When the linker does not search system libs (e.g. conda clang): `cmake -B build-linux -DCMAKE_BUILD_TYPE=Release -DEXTRA_LDFLAGS="-L/usr/lib64 -lusb-1.0"` (use `-L/usr/lib` if 64-bit libs are there).
- Link-time optimisation: see below.
- Disable tools or examples: `cmake -B build-linux -DCMAKE_BUILD_TYPE=Release -DBUILD_TOOLS=OFF` or `-DBUILD_EXAMPLES=OFF`

**Link-time optimisation (LTO)** — LTO lets the compiler optimise across translation units at link time, which can produce smaller or faster binaries. Enable it by passing `-DUSE_LTO=ON` when configuring:

```bash
cmake -B build-linux -DCMAKE_BUILD_TYPE=Release -DUSE_LTO=ON
cmake --build build-linux
```

The CMake build adds `-flto` to both compile and link. With **Clang**, it also sets `-fuse-ld=lld` so the LLVM linker (ld.lld) is used for LTO instead of the GNU gold plugin; that avoids environments where the gold LTO plugin (e.g. `LLVMgold.so`) is missing or not found. With **GCC**, plain `-flto` is used.

If you build with **Clang and LTO** and the shared library fails to link (e.g. undefined or missing symbol related to the version script), the upstream `libinfnoise.version` script lists a symbol `readRawData` that does not exist in the code; ld.lld rejects the mismatch. Apply `libinfnoise.version.patch` from the project root (it removes `readRawData` from the script), then reconfigure and build:

```bash
# From the project root, before configuring
patch -p0 < libinfnoise.version.patch
cd infnoise-0.3.3/software
cmake -B build-linux -DCMAKE_BUILD_TYPE=Release -DUSE_LTO=ON -DCMAKE_C_COMPILER=clang
cmake --build build-linux
```

What gets installed:

| Item | Path |
|------|------|
| Binary | `/usr/local/sbin/infnoise` |
| udev rules | `/usr/local/lib/udev/rules.d/75-infnoise.rules` |
| systemd unit | `/usr/local/lib/systemd/system/infnoise.service` |

The default `infnoise.service` runs:

`/usr/local/sbin/infnoise --dev-random --daemon --pidfile /var/run/infnoise.pid`

So the daemon feeds entropy into `/dev/random` whenever the device is present.

---

## 6. Deploy udev and systemd (after make install or cmake --install)

Preferred: from the project root, run the deploy script. It installs the udev rule, the systemd override unit, the startup-order drop-in, enables and starts the service.

```bash
./deploy-infnoise.sh
```

Manual steps (when not using the script): copy the udev rule to `/etc/udev/rules.d/`, reload udev and trigger; install `infnoise.service.override` as `/etc/systemd/system/infnoise.service`; add the `order-before-entropy.conf` drop-in; run `systemctl daemon-reload`, `systemctl enable infnoise.service`, `systemctl start infnoise.service` (or `udevadm trigger`). See `deploy-infnoise.sh` for the exact commands.

---

## 7. Startup order: run before entropy-dependent services

The TRNG should feed entropy into `/dev/random` *before* services that depend on randomness. Otherwise those services may block at startup (e.g. SSH waiting for entropy for key exchange) or use weaker randomness.

Most critical services to start after infnoise:

| Service | Why it needs entropy early |
|--------|-----------------------------|
| `sshd` (OpenSSH) | First SSH connection can block until enough entropy is available; key exchange and session keys need good randomness. |
| `httpd` (Apache) / `nginx` | TLS handshakes, session IDs, and other crypto need entropy; slow or weak randomness can cause delays or security issues. |

To make `infnoise` start *before* these services, add a systemd *drop-in* so the main unit file stays unchanged and is still updated by `make install`:

```bash
sudo mkdir -p /etc/systemd/system/infnoise.service.d
sudo tee /etc/systemd/system/infnoise.service.d/order-before-entropy.conf << 'EOF'
[Unit]
# Start TRNG before services that need entropy (ignore if a service is not installed)
Before=sshd.service httpd.service nginx.service
EOF
sudo systemctl daemon-reload
```

If other services that need entropy early are used (e.g. a VPN, a custom TLS daemon), add them to the `Before=` list in that file, then run `sudo systemctl daemon-reload` again.

After a reboot, when the TRNG is plugged in, systemd will start `infnoise` before starting `sshd`, `httpd`, or `nginx`, so they see a filled entropy pool when they start.

---

## 8. Persistence after reboot

Persistence is achieved by:

1. udev rules

   When the Infinite Noise USB device (VID=0403, PID=6015) is plugged in, udev triggers the systemd unit `infnoise.service` (via the rule that sets `SYSTEMD_WANTS=infnoise.service`).

2. systemd service

   The `infnoise` service runs the daemon with `--dev-random --daemon`, so entropy is fed into `/dev/random` for as long as the device is present.

3. Enabled unit

   `systemctl enable infnoise.service` ensures the unit is considered when udev requests it.

So:

- After first install:

   Plug in the TRNG (or leave it in), run `sudo systemctl enable infnoise.service`. If the service did not start via udev, run `sudo udevadm trigger` (do not use `systemctl start infnoise` — it can hang; Section 12 (Troubleshooting).

- After every reboot:

   Leave the TRNG plugged in (or plug it in after boot). Once the device is detected, udev will start `infnoise.service` automatically; no extra commands are required.

---

## 9. Verify that the TRNG is in use

`entropy_avail` alone is not proof: the kernel has other entropy sources (interrupts, jitter, etc.), so the value can stay at 256 even with the TRNG unplugged. The only process that feeds the pool via `RNDADDENTROPY` is infnoise (with `--dev-random`); that process only runs when it has the USB TRNG device open. So: if infnoise is running and has `/dev/random` open (see step 2 below), the TRNG is connected and the daemon is feeding the pool. Unplug the device → the process exits → no more TRNG feed. Optional direct proof: run `strace` (step 4) and observe `RNDADDENTROPY` ioctls from the infnoise process.

### 9.1 Verifying that the TRNG feeds `/dev/random`
1. Service is running

```bash
sudo systemctl status infnoise
```

The output should show `active (running)` and the main process running `/usr/local/sbin/infnoise --dev-random --daemon ...`.

2. Process has `/dev/random` open for writing

The daemon keeps `/dev/random` open and uses the `RNDADDENTROPY` ioctl to add entropy. Check that the running infnoise process has `/dev/random` in its open file descriptors:

```bash
sudo ls -l /proc/$(pgrep -f 'infnoise.*dev-random')/fd/ | grep random
# or
sudo lsof -p $(pgrep -f 'infnoise.*dev-random') 2>/dev/null | grep random
```

The list should include `/dev/random` (read-write). If the process is not running, these commands will show nothing or an error. This is the proof: only infnoise feeds the pool via RNDADDENTROPY, and it only runs when the USB TRNG is present.

3. Entropy pool refills when drained (optional; refill rate comparison)

Run in parallel:

- Terminal 1

   Show entropy count every second (use this loop; `watch` can segfault in some environments):

```bash
   while true; do cat /proc/sys/kernel/random/entropy_avail; sleep 1; done
```

- Terminal 2

   Drain the pool:

```bash
   dd if=/dev/random of=/dev/null bs=4096 count=50 status=progress
```

Interpretation: If `entropy_avail` stays stable or recovers quickly while draining, the TRNG is likely helping. Note: `entropy_avail` can stay at 256 even with the TRNG unplugged (other kernel sources). Definitive proof is step 1 + step 2 (running process with `/dev/random` open).

4. Optional: confirm RNDADDENTROPY ioctls (direct proof)

```bash
sudo strace -f -e ioctl -p $(pgrep -f 'infnoise.*dev-random') 2>&1
```

Look for `ioctl(3, RNDADDENTROPY, {entropy_count=..., buf_size=64, ...}) = 0`. That is fd 3 (/dev/random), the add-entropy ioctl, return 0 = success. So the daemon is feeding the pool.

Why draining the pool (e.g. `dd if=/dev/random of=/dev/null`) in parallel with strace does not show extra activity: the daemon only adds entropy. It opens `/dev/random` and periodically calls `RNDADDENTROPY` to push data into the kernel pool; it never reads from `/dev/random`. When a process reads from `/dev/random`, the kernel serves bytes from its pool to the reader (e.g. dd). That read path is entirely inside the kernel and does not involve the infnoise process. Infnoise is not notified when the pool is drained; it keeps running on its own schedule (USB collection and periodic RNDADDENTROPY). Strace will show the same periodic ioctls whether or not dd is running.

Other lines in the output: `USBDEVFS_SUBMITURB` submits a USB read from the TRNG; `USBDEVFS_REAPURBNDELAY` reaps the completed transfer. `REAPURBNDELAY` sometimes returns `-1 EAGAIN (Resource temporarily unavailable)` — that is normal. It means no transfer completed within the wait; the daemon retries and the next reap often returns 0. So `EAGAIN` is expected and not an error. `RNDGETENTCNT` is the daemon reading the current entropy count. Use Ctrl+C to exit strace.

---

### 9.2 Other useful checks

- List devices:

  `sudo infnoise --list-devices` — confirms the token is visible to the software.

- See plug/unplug in logs: run `journalctl -u infnoise -f`. When the USB is unplugged, the log shows: `infnoise: Error: USB read failed`, then `Main process exited, code=exited, status=1/FAILURE`, then `Scheduled restart job` and the service starting again (Restart=always). When the device is plugged back in, the restarted process attaches and runs normally. For raw udev add/remove events use `udevadm monitor`.

- Quick sanity check (device + health, no daemon):

  Stop the service first (`sudo systemctl stop infnoise`), then run:  
  `sudo infnoise --debug --no-output`  
  (Stop with Ctrl+C after a few lines; the output should show “OK to use data” and entropy/K estimates.) Then start the service again: `sudo systemctl start infnoise`.

---

## 10. Optional configuration

A config file used by a *custom* systemd service may be created optionally (the default unit installed by `cmake --install` does not use it; this is for advanced setups or when using a service that reads config).

- Copy the sample:

  `sudo cp infnoise-0.3.3/software/init_scripts/infnoise.conf.systemd /etc/infnoise.conf`

- Edit `/etc/infnoise.conf` to set multiplier or serial number if needed (see comments in that file).  
- If a variant service is installed that uses `/usr/bin/infnoise` or `/usr/sbin/infnoise` with `EnvironmentFile=/etc/infnoise.conf`, this file will be used.

---

## 11. Manual usage (without daemon)

If the systemd service is *stopped*, infnoise can be run manually:

```bash
# Feed entropy into /dev/random (run in foreground; stop with Ctrl+C)
sudo /usr/local/sbin/infnoise --dev-random

# Or write raw/whitened random bytes to a file
sudo /usr/local/sbin/infnoise > randbytes
sudo /usr/local/sbin/infnoise --raw > rawbytes
```

Do not run the daemon and manual `infnoise` at the same time on the same device.

---

## 12. Troubleshooting

| Issue | What to do |
|-------|------------|
| `systemctl start infnoise` takes forever or `systemctl restart infnoise` fails with "A dependency job for infnoise.service failed" | The service has `BindsTo=dev-infnoise.device`; systemd tries to activate that device unit (which often does not exist), so start hangs and restart fails. *Preferred:* start/restart via udev: with the TRNG plugged in, run `sudo udevadm trigger` (or unplug and replug the token). To restart a running daemon: `sudo systemctl stop infnoise` then `sudo udevadm trigger`. *Optional:* add the drop-in under "Manual start without hanging" below so `systemctl start` and `systemctl restart` work. |
| `infnoise` not found | Use full path `/usr/local/sbin/infnoise`, or ensure `/usr/local/sbin` is in root’s `PATH`. |
| Service does not start when device is plugged in | Ensure udev rules are in a directory udev scans (e.g. `/etc/udev/rules.d/75-infnoise.rules`), run `udevadm control --reload-rules`, `udevadm trigger`, and `systemctl daemon-reload`; then unplug and replug the TRNG and check `systemctl status infnoise`. |
| “Permission denied” or device busy | Ensure no other process (e.g. another `infnoise` or a serial driver) is using the device; the udev rule sets `GROUP="dialout"` and `MODE="0664"` — the user account may be in group `dialout` for non-root access when running infnoise manually. |
| Build fails (e.g. missing ftdi.h) | Enable EPEL and install `libftdi-devel` (and `libusb-devel`) as in Section 4 (Install build dependencies). |
| Service starts but entropy not used | Confirm with `systemctl status infnoise` that the process is running and that the TRNG is the one connected (VID 0403, PID 6015). |

### Manual start without hanging

The service has `BindsTo=dev-infnoise.device` and `After=dev-infnoise.device`; that device unit often does not exist, so start hangs and restart fails. A drop-in with empty `BindsTo=` does not clear it (systemd merges list directives). Use the full override below.

1. Debug (see what systemd actually uses)

```bash
systemctl show infnoise.service -p BindsTo -p After
```

If the output still shows `BindsTo=dev-infnoise.device`, a drop-in with empty `BindsTo=` did not clear it (systemd merges list directives from all files).

2. Fix: use a full override unit

Install a full unit file that omits `BindsTo` and `After` so systemd never sees that dependency:

```bash
# From the project root (e.g. ~/tmp/trng)
sudo cp infnoise.service.override /etc/systemd/system/infnoise.service

# Remove the drop-in if it was added (it does not clear BindsTo)
sudo rm -f /etc/systemd/system/infnoise.service.d/no-wait-device.conf

sudo systemctl daemon-reload
```

Check that the dependency is gone:

```bash
systemctl show infnoise.service -p BindsTo -p After
# BindsTo should be empty.
```

Then `sudo systemctl start infnoise` and `sudo systemctl restart infnoise` work. Other drop-ins (e.g. `order-before-entropy.conf`) in `infnoise.service.d/` still apply. The service will no longer stop automatically when the device is unplugged; stop it with `sudo systemctl stop infnoise`.

---

## 13. Summary checklist

- [ ] Install EPEL and build deps: `sudo dnf install -y epel-release && sudo dnf install -y gcc make libftdi-devel libusb-devel`
- [ ] Build: `cd infnoise-0.3.3/software && cmake -B build-linux -DCMAKE_BUILD_TYPE=Release && cmake --build build-linux`
- [ ] Install: `sudo cmake --install infnoise-0.3.3/software/build-linux`
- [ ] Deploy service (preferred): `./deploy-infnoise.sh` — udev rule, systemd override, startup-order drop-in, enable and start.
- [ ] Plug in the Infinite Noise TRNG; after boot or when plugged in, the TRNG will be used automatically for system entropy.

---

## 14. Licence

- **Patches** (the CMake build patch `infnoise-cmake.patch` and `libinfnoise.version.patch`) are under **CC0 1.0 Universal** (Public Domain Dedication): [https://creativecommons.org/publicdomain/zero/1.0/](https://creativecommons.org/publicdomain/zero/1.0/).

- **This documentation** is under **Creative Commons Attribution 4.0 International (CC BY 4.0)**: [https://creativecommons.org/licenses/by/4.0/](https://creativecommons.org/licenses/by/4.0/).

