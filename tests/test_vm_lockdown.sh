#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")"
source lib/assert.sh

REPO_ROOT=$(cd .. && pwd)
SCRIPT=$REPO_ROOT/roles/dev-vms/files/vm-lockdown
FILTERS=$REPO_ROOT/roles/dev-vms/files/network-lockdown
FIXTURES=$(pwd)/fixtures/bin

setup() {
  SANDBOX=$(mktemp -d)
  export HOME=$SANDBOX/home
  export VM_CONNECT=stub:///test
  export STUB_LOG=$SANDBOX/stub.log
  export STUB_DUMPXML=$SANDBOX/domain.xml
  export STUB_DEVICE_XML=$SANDBOX/device.xml
  export PATH=$FIXTURES:$PATH
  unset STUB_DOMSTATE STUB_SSH_EXIT STUB_SSH_EXEC STUB_VIRSH_UPDATE_DEVICE_EXIT
  mkdir -p "$HOME"
  : > "$STUB_LOG"
}

teardown() { rm -rf "$SANDBOX"; }

# A domain as `virsh dumpxml --inactive` prints it; $1 is the interface's filterref
# element(s), possibly none.
domain_xml() {
  cat > "$STUB_DUMPXML" <<XML
<domain type='kvm'>
  <name>myvm</name>
  <devices>
    <disk type='file' device='disk'>
      <source file='/pool/myvm.qcow2'/>
    </disk>
    <interface type='network'>
      <mac address='52:54:00:aa:bb:cc'/>
      <source network='default'/>
      <model type='virtio'/>
$1
      <address type='pci' domain='0x0000' bus='0x01' slot='0x00' function='0x0'/>
    </interface>
    <console type='pty'/>
  </devices>
</domain>
XML
}

echo "vm-lockdown: requires a name, and only accepts on/off"
setup
OUT=$("$SCRIPT" 2>&1); STATUS=$?
assert_eq "no name exits non-zero" 1 "$STATUS"
assert_contains "no name prints usage" "$OUT" "usage"
OUT=$("$SCRIPT" myvm maybe 2>&1); STATUS=$?
assert_eq "an unknown mode exits non-zero" 1 "$STATUS"
assert_contains "an unknown mode prints usage" "$OUT" "usage"
assert_eq "an unknown mode never reaches virsh or ssh" "" "$(cat "$STUB_LOG")"
teardown

echo "vm-lockdown: with no mode, reports the VM's current filter and changes nothing"
setup
domain_xml "      <filterref filter='vm-egress-lockdown'/>"
OUT=$("$SCRIPT" myvm 2>&1); STATUS=$?
assert_eq "exits 0" 0 "$STATUS"
assert_contains "a locked-down VM reads as on" "$OUT" "on (vm-egress-lockdown"
domain_xml "      <filterref filter='vm-egress-open'/>"
OUT=$("$SCRIPT" myvm 2>&1)
assert_contains "an open VM reads as off" "$OUT" "off (vm-egress-open"
domain_xml ""
OUT=$("$SCRIPT" myvm 2>&1)
assert_contains "a VM with no filter is called out" "$OUT" "no nwfilter at all"
LOG=$(cat "$STUB_LOG")
assert_contains "reads the persistent definition, name via --domain" "$LOG" "dumpxml --domain myvm --inactive"
assert_not_contains "doesn't touch the interface" "$LOG" "update-device"
assert_not_contains "doesn't ssh into the VM" "$LOG" "ssh "
teardown

echo "vm-lockdown: off swaps a running VM to the open filter and removes its proxy settings"
setup
export STUB_DOMSTATE=running
domain_xml "      <filterref filter='vm-egress-lockdown'/>"
OUT=$("$SCRIPT" myvm off 2>&1); STATUS=$?
assert_eq "exits 0" 0 "$STATUS"
LOG=$(cat "$STUB_LOG")
assert_contains "updates the interface live and persistently" "$LOG" "update-device --domain myvm --file"
assert_contains "...with both flags" "$LOG" "--live --config"
DEVICE=$(cat "$STUB_DEVICE_XML")
assert_contains "the device carries the open filter" "$DEVICE" "<filterref filter='vm-egress-open'/>"
assert_not_contains "the lockdown filter is gone" "$DEVICE" "vm-egress-lockdown"
assert_contains "the MAC that identifies the interface is kept" "$DEVICE" "<mac address='52:54:00:aa:bb:cc'/>"
assert_contains "the PCI address is kept" "$DEVICE" "bus='0x01'"
assert_eq "the device is just the interface element" "<interface type='network'>" "$(head -1 "$STUB_DEVICE_XML" | sed 's/^ *//')"
assert_not_contains "nothing else from the domain leaks in" "$DEVICE" "<disk"
assert_contains "tells the VM to drop its proxy settings" "$LOG" "ssh myvm sudo bash -s -- off http://192.168.122.1:3128"
assert_contains "says the VM is open" "$OUT" "lockdown off"
assert_contains "warns that running programs keep the old proxy" "$OUT" "keep their old proxy settings"
teardown

echo "vm-lockdown: on swaps a running VM to the lockdown filter and adds its proxy settings"
setup
export STUB_DOMSTATE=running
domain_xml "      <filterref filter='vm-egress-open'/>"
OUT=$("$SCRIPT" myvm on 2>&1); STATUS=$?
assert_eq "exits 0" 0 "$STATUS"
DEVICE=$(cat "$STUB_DEVICE_XML")
assert_contains "the device carries the lockdown filter" "$DEVICE" "<filterref filter='vm-egress-lockdown'/>"
assert_not_contains "the open filter is gone" "$DEVICE" "vm-egress-open"
LOG=$(cat "$STUB_LOG")
assert_contains "tells the VM to add its proxy settings" "$LOG" "ssh myvm sudo bash -s -- on http://192.168.122.1:3128"
assert_contains "says the VM is locked down" "$OUT" "lockdown on"
teardown

echo "vm-lockdown: with the filter already in place, updates the proxy settings without swapping it again"
setup
export STUB_DOMSTATE=running
domain_xml "      <filterref filter='vm-egress-open'/>"
OUT=$("$SCRIPT" myvm off 2>&1); STATUS=$?
assert_eq "exits 0" 0 "$STATUS"
LOG=$(cat "$STUB_LOG")
assert_not_contains "leaves the interface alone (a swap briefly unfilters the VM)" "$LOG" "update-device"
assert_contains "still updates the proxy settings" "$LOG" "ssh myvm sudo bash -s -- off"
teardown

echo "vm-lockdown: handles an interface with no filter, or one with parameters"
setup
export STUB_DOMSTATE=running
domain_xml ""
OUT=$("$SCRIPT" myvm on 2>&1); STATUS=$?
assert_eq "no filter: exits 0" 0 "$STATUS"
assert_contains "no filter: one is added" "$(cat "$STUB_DEVICE_XML")" "<filterref filter='vm-egress-lockdown'/>"
domain_xml "      <filterref filter='clean-traffic'>
        <parameter name='IP' value='192.168.122.50'/>
      </filterref>"
OUT=$("$SCRIPT" myvm off 2>&1); STATUS=$?
assert_eq "parameterised filter: exits 0" 0 "$STATUS"
DEVICE=$(cat "$STUB_DEVICE_XML")
assert_eq "parameterised filter: exactly one filterref is left" 1 "$(grep -c '<filterref' <<<"$DEVICE")"
assert_not_contains "parameterised filter: its parameters go with it" "$DEVICE" "<parameter"
assert_not_contains "parameterised filter: no stray closing tag" "$DEVICE" "</filterref>"
teardown

echo "vm-lockdown: refuses a VM that isn't running, since its proxy settings can't follow"
setup
domain_xml "      <filterref filter='vm-egress-lockdown'/>"
OUT=$("$SCRIPT" myvm off 2>&1); STATUS=$?
assert_eq "exits non-zero" 1 "$STATUS"
assert_contains "says why" "$OUT" "is shut off; start it first"
assert_not_contains "leaves the filter alone" "$(cat "$STUB_LOG")" "update-device"
teardown

echo "vm-lockdown: changes nothing when the VM can't be reached over ssh"
setup
export STUB_DOMSTATE=running
export STUB_SSH_EXIT=255
domain_xml "      <filterref filter='vm-egress-lockdown'/>"
OUT=$("$SCRIPT" myvm off 2>&1); STATUS=$?
assert_eq "exits non-zero" 1 "$STATUS"
assert_contains "says nothing changed" "$OUT" "nothing changed"
assert_not_contains "leaves the filter alone" "$(cat "$STUB_LOG")" "update-device"
teardown

echo "vm-lockdown: refuses a VM with more than one network interface"
setup
export STUB_DOMSTATE=running
domain_xml "      <filterref filter='vm-egress-lockdown'/>"
sed -i "s|    <console type='pty'/>|    <interface type='bridge'>\n      <mac address='52:54:00:dd:ee:ff'/>\n    </interface>\n&|" "$STUB_DUMPXML"
OUT=$("$SCRIPT" myvm off 2>&1); STATUS=$?
assert_eq "exits non-zero" 1 "$STATUS"
assert_contains "says why" "$OUT" "has 2 network interfaces"
assert_not_contains "leaves both alone" "$(cat "$STUB_LOG")" "update-device"
teardown

# clean-traffic accepts all outbound IPv4 in ebtables before an <ip> rule is reached, so
# an <ip> drop is dead; only an iptables-level (<all>) match keeps VMs apart.
echo "nwfilters: both block the VM segment with a rule that is actually reached"
for f in vm-egress-lockdown vm-egress-open; do
  RULES=$(sed 's/<!--.*-->//' "$FILTERS/$f.xml")
  assert_contains "$f drops everything to 192.168.122.0/24" "$RULES" "<all dstipaddr='192.168.122.0' dstipmask='255.255.255.0'/>"
  assert_not_contains "$f has no <ip> rule" "$RULES" "<ip "
done

finish
