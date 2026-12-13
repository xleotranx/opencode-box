"""Compare time from docker start to the first successful HTTP health probe."""

import argparse
import secrets
import statistics
import subprocess
import time


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def benchmark(image, runs):
    results = {"fresh": [], "restart": []}
    for run in range(runs):
        container = docker(
            "create", "-e", "OPENCODE_PASSWORD=" + secrets.token_hex(32),
            "--read-only", "--tmpfs", "/tmp:exec",
            "-v", "/home/dev", "-v", "/workspace", image,
        )
        try:
            for phase, samples in results.items():
                start = time.monotonic()
                docker("start", container)
                docker("exec", container, "sh", "-c",
                       "for i in $(seq 1 1200); do healthcheck.sh && exit 0; "
                       "sleep .1; done; exit 1")
                samples.append(time.monotonic() - start)
                print(f"{image} run {run + 1} {phase} {samples[-1]:.3f}s", flush=True)
                docker("stop", container)
        finally:
            docker("rm", "-fv", container)
    for phase, samples in results.items():
        print(f"{image} median {phase} {statistics.median(samples):.3f}s")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", nargs="+")
    parser.add_argument("--runs", type=int, default=3)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    for image in args.images:
        benchmark(image, args.runs)
