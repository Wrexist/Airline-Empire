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
    parser.add_argument('--fallback', help='regular expression to use when --name/--match finds '
                        'nothing the runtime supports (a newer image may drop an older device '
                        'type from a newer runtime: iPhone 17 Pro is not offered on iOS 27.1)')
    parser.add_argument('--status-bar', action='store_true',
                        help='override the status bar for captures (9:41, full battery)')
    args = parser.parse_args()

    # The pinned runtime first, then the image's other runtimes of the same
    # major version, newest first. On the xcode-27 image the iOS 27.1 runtime
    # is the iPhone Duo's alone (it lists one device type, and creating any
    # iPhone or iPad on it fails with SimError 403); ordinary devices live on
    # iOS 27.2 there.
    major = args.runtime.split('.')[0]
    others = sorted({r['identifier'].split('SimRuntime.')[-1]
                     for r in simctl('runtimes')['runtimes']
                     if r.get('isAvailable') and re.fullmatch(rf'iOS-{major}-[0-9]+', r['identifier'].split('SimRuntime.')[-1])},
                    key=lambda i: [int(p) for p in re.findall(r'[0-9]+', i)], reverse=True)
    suffixes = ['iOS-' + args.runtime.replace('.', '-')]
    suffixes += [o for o in others if o not in suffixes]

    patterns = [(args.name, args.match)]
    if args.fallback:
        patterns.append((None, args.fallback))
    udid = None
    for suffix in suffixes:
        for exact, expression in patterns:
            udid = pick(args, suffix, exact, expression)
            if udid:
                break
        if udid:
            break
    if not udid:
        subprocess.run(['xcrun', 'simctl', 'list', 'devicetypes'])
        raise SystemExit(f'No simulator matching {args.name or args.match!r}'
                         f'{" or " + repr(args.fallback) if args.fallback else ""} exists or '
                         f'could be created on iOS {args.runtime}.')
    finish(args, udid)


def pick(args, suffix, exact, expression):
    def wanted(name):
        return name == exact if exact else re.search(expression, name) is not None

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
        print(f"Using {device['name']} on {suffix}: {udid}", file=sys.stderr)
    else:
        runtimes = [r for r in simctl('runtimes')['runtimes']
                    if r.get('isAvailable') and r['identifier'].endswith(suffix)]
        if not runtimes:
            print(f"No available runtime ends in {suffix}.", file=sys.stderr)
            return None
        runtime = runtimes[0]
        supported = {t['identifier'] for t in runtime.get('supportedDeviceTypes', [])}
        # The runtime's own `supportedDeviceTypes` list is tried first but not
        # trusted to be complete: on the xcode-27 image it left out every
        # iPhone Pro on iOS 27.1, so filtering by it found nothing at all.
        # `simctl create` is the real test, and says why when it refuses.
        types = [t for t in simctl('devicetypes')['devicetypes'] if wanted(t['name'])]
        print(f"Runtime {runtime['identifier']}: {len(supported)} listed device types; "
              f"candidates {[t['name'] for t in types]}", file=sys.stderr)
        for device_type in sorted(types, key=lambda t: (t['identifier'] in supported,
                                                        preference(t['name'])), reverse=True):
            made = subprocess.run(['xcrun', 'simctl', 'create', device_type['name'],
                                   device_type['identifier'], runtime['identifier']],
                                  capture_output=True, text=True)
            if made.returncode == 0:
                udid = made.stdout.strip()
                print(f"Created {device_type['name']} on {suffix}: {udid}", file=sys.stderr)
                break
            print(f"Could not create {device_type['name']}: {made.stderr.strip()}", file=sys.stderr)
        if not udid:
            print(f"Nothing matching {exact or expression!r} could be made on {suffix}.",
                  file=sys.stderr)
    return udid


def finish(args, udid):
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
