#!/usr/bin/env python3
"""Resolve, create if missing, and boot one simulator on one pinned iOS runtime.

The macOS workflows pin a simulator *runtime* as well as an Xcode (the reasons
live beside each pin). Each used to carry its own inline lookup that failed
with "not installed" when the runner image had the runtime but had not
pre-created that device on it — which the `xcode-27` preview image does for
iPhone Duo, and may do for any device its simulator list moves past. This finds
an existing device first, creates one from the matching device type second,
and fails with the image's runtimes and device types in the log otherwise.

    pick-simulator.py --runtime 27.1 --name 'iPhone 17 Pro Max' --status-bar
    pick-simulator.py --runtime 27.1 --match '^iPad' --avoid 'Pro|mini'

Writes `id=<udid>` to $GITHUB_OUTPUT when set, and prints the UDID.
"""
import argparse
import json
import os
import re
import subprocess
import sys


def simctl(*args):
    return json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', *args, '--json']))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--runtime', required=True, help='iOS runtime version, e.g. 27.1')
    which = parser.add_mutually_exclusive_group(required=True)
    which.add_argument('--name', help='exact device (type) name')
    which.add_argument('--match', help='regular expression on the device (type) name')
    parser.add_argument('--avoid', help='prefer names that do NOT match this expression')
    parser.add_argument('--status-bar', action='store_true',
                        help='override the status bar for captures (9:41, full battery)')
    args = parser.parse_args()

    suffix = 'iOS-' + args.runtime.replace('.', '-')

    def wanted(name):
        return name == args.name if args.name else re.search(args.match, name) is not None

    def preference(name):
        # Names that avoid the expression first, then the highest name — the
        # newest generation where names differ only by chip.
        return (not (args.avoid and re.search(args.avoid, name)), name)

    devices = [d for runtime, entries in simctl('devices', 'available')['devices'].items()
               if runtime.endswith(suffix)
               for d in entries if d.get('isAvailable') and wanted(d['name'])]
    udid = None
    if devices:
        device = max(devices, key=lambda d: preference(d['name']))
        udid = device['udid']
        print(f"Using {device['name']} on iOS {args.runtime}: {udid}", file=sys.stderr)
    else:
        runtimes = [r for r in simctl('runtimes')['runtimes']
                    if r.get('isAvailable') and r['identifier'].endswith(suffix)]
        if not runtimes:
            subprocess.run(['xcrun', 'simctl', 'list', 'runtimes'])
            raise SystemExit(f'The iOS {args.runtime} simulator runtime is not on this runner image.')
        runtime = runtimes[0]
        supported = {t['identifier'] for t in runtime.get('supportedDeviceTypes', [])}
        types = [t for t in simctl('devicetypes')['devicetypes']
                 if wanted(t['name']) and (not supported or t['identifier'] in supported)]
        for device_type in sorted(types, key=lambda t: preference(t['name']), reverse=True):
            made = subprocess.run(['xcrun', 'simctl', 'create', device_type['name'],
                                   device_type['identifier'], runtime['identifier']],
                                  capture_output=True, text=True)
            if made.returncode == 0:
                udid = made.stdout.strip()
                print(f"Created {device_type['name']} on iOS {args.runtime}: {udid}", file=sys.stderr)
                break
            print(f"Could not create {device_type['name']}: {made.stderr.strip()}", file=sys.stderr)
        if not udid:
            subprocess.run(['xcrun', 'simctl', 'list', 'devicetypes'])
            raise SystemExit(f'No simulator matching {args.name or args.match!r} exists or could be '
                             f'created on iOS {args.runtime}.')

    # `boot` fails on a device that is already booted; `bootstatus -b` is the
    # real check, and waits for the first boot to finish before XCTest asks
    # for an app launch.
    subprocess.run(['xcrun', 'simctl', 'boot', udid])
    subprocess.run(['xcrun', 'simctl', 'bootstatus', udid, '-b'], check=True)
    if args.status_bar:
        subprocess.run(['xcrun', 'simctl', 'status_bar', udid, 'override', '--time', '9:41',
                        '--dataNetwork', 'wifi', '--wifiMode', 'active', '--wifiBars', '3',
                        '--batteryState', 'charged', '--batteryLevel', '100'], check=True)

    output = os.environ.get('GITHUB_OUTPUT')
    if output:
        with open(output, 'a') as f:
            f.write('id=' + udid + '\n')
    print(udid)


if __name__ == '__main__':
    main()
