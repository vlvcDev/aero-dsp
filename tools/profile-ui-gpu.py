#!/usr/bin/env python3
"""Sample read-only Linux DRM client GPU counters without sudo.

Examples:
  python3 tools/profile-ui-gpu.py --pid 1234 --seconds 20
  python3 tools/profile-ui-gpu.py --seconds 20 --output /tmp/gpu.json

Requires readable /proc/<pid>/fdinfo and driver-provided drm-engine counters.
Percentages measure engine active time, not frequency-normalized utilization.
Memory values are snapshots; shared buffers must not be summed across clients.
Specification: https://docs.kernel.org/gpu/drm-usage-stats.html
"""
import argparse
import json
import os
from pathlib import Path
import time

MEMORY_PREFIXES = ('drm-total-', 'drm-shared-', 'drm-resident-',
                   'drm-memory-', 'drm-purgeable-', 'drm-active-')


def parse_fdinfo(text):
    values = dict(line.split(':', 1) for line in text.splitlines() if ':' in line)
    values = {key: value.strip() for key, value in values.items()}
    if 'drm-driver' not in values or 'drm-client-id' not in values:
        return None
    engines, capacity, memory = {}, {}, {}
    for key, value in values.items():
        if key.startswith('drm-engine-capacity-'):
            capacity[key.removeprefix('drm-engine-capacity-')] = max(1, int(value))
        elif key.startswith('drm-engine-'):
            number, unit = value.split()
            if unit == 'ns':
                engines[key.removeprefix('drm-engine-')] = int(number)
        elif key.startswith(MEMORY_PREFIXES) and not key.startswith('drm-total-cycles-'):
            parts = value.split()
            multiplier = {'B': 1, 'KiB': 1024, 'MiB': 1048576}.get(parts[1] if len(parts) > 1 else 'B')
            if multiplier is not None:
                memory[key.removeprefix('drm-')] = int(parts[0]) * multiplier
    return {'driver': values['drm-driver'], 'device': values.get('drm-pdev', 'non-PCI'),
            'client_id': values['drm-client-id'], 'engines': engines,
            'capacity': capacity, 'memory_bytes': memory}


def snapshot(pids=None):
    clients = {}
    processes = [Path('/proc') / str(pid) for pid in pids] if pids else Path('/proc').glob('[0-9]*')
    for proc in processes:
        try:
            name = (proc / 'comm').read_text().strip()
            executable = os.readlink(proc / 'exe')
            descriptors = list((proc / 'fdinfo').iterdir())
        except OSError:
            continue
        for descriptor in descriptors:
            try:
                client = parse_fdinfo(descriptor.read_text())
            except (OSError, ValueError):
                continue
            if client is None or not client['engines']:
                continue
            key = (client['driver'], client['device'], client['client_id'])
            if key in clients:
                if int(proc.name) not in clients[key]['pids']:
                    clients[key]['pids'].append(int(proc.name))
                continue
            client.update(pids=[int(proc.name)], process=name, executable=executable,
                          timestamp_ns=time.monotonic_ns())
            clients[key] = client
    return clients


def compare(previous, current):
    rows = []
    for key, now in current.items():
        before = previous.get(key)
        if before is None:
            continue
        elapsed = now['timestamp_ns'] - before['timestamp_ns']
        active, capacity_percent = {}, {}
        for engine, value in now['engines'].items():
            # Kernel documentation allows temporary regressions; hold high-water mark.
            value = max(value, before['engines'].get(engine, value))
            now['engines'][engine] = value
            percent = 100 * (value - before['engines'].get(engine, value)) / elapsed
            active[engine] = round(percent, 4)
            capacity_percent[engine] = round(percent / now['capacity'].get(engine, 1), 4)
        rows.append({key: value for key, value in now.items() if key not in ('timestamp_ns', 'engines')} |
                    {'elapsed_seconds': elapsed / 1e9, 'engine_active_percent': active,
                     'engine_capacity_percent': capacity_percent})
    return sorted(rows, key=lambda row: sum(row['engine_active_percent'].values()), reverse=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--pid', type=int, action='append', help='process to sample; may repeat; default all readable processes')
    parser.add_argument('--seconds', type=float, default=20, help='bounded total sample duration (default 20)')
    parser.add_argument('--interval', type=float, default=1, help='sampling interval (default 1 second)')
    parser.add_argument('--output', type=Path, help='also save the JSON report to this path')
    args = parser.parse_args()
    if not 0 < args.seconds <= 300 or not 0 < args.interval <= args.seconds:
        parser.error('seconds must be 0–300, and interval must be positive and no greater than seconds')
    initial = snapshot(args.pid)
    if not initial:
        report = {'status': 'unavailable', 'message': 'No readable DRM engine counters. Check the PID is running, run on the host as its owner, and check that the GPU driver exports /proc/PID/fdinfo counters. No sudo or system changes attempted.'}
    else:
        previous = initial
        samples = []
        started = time.monotonic()
        deadline = started + args.seconds
        while time.monotonic() < deadline:
            time.sleep(min(args.interval, max(0, deadline - time.monotonic())))
            current = snapshot(args.pid)
            samples.append({'offset_seconds': round(time.monotonic() - started, 3),
                            'clients': compare(previous, current)})
            previous = current
        report = {'status': 'ok', 'duration_seconds': time.monotonic() - started,
                  'method': 'DRM engine active-time deltas; device/client-id deduplicated; not frequency normalized. Capacity percentage divides by engine capacity. Shared memory may appear in multiple clients.',
                  'source': 'https://docs.kernel.org/gpu/drm-usage-stats.html',
                  'summary': compare(initial, previous), 'samples': samples}
    encoded = json.dumps(report, indent=2) + '\n'
    if args.output:
        args.output.write_text(encoded)
    print(encoded, end='')
    return 0 if report['status'] == 'ok' else 2


if __name__ == '__main__':
    raise SystemExit(main())
