#!/usr/bin/env python3
"""Validate event identity, routing fail-closed states and durable replay without a PBX."""
import importlib.util
import contextlib
import io
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

sys.dont_write_bytecode = True

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('bridge', root / 'scripts/phone-agent-runtime.py')
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)
class Socket:
    def __init__(self): self.data = b''
    def sendall(self, value): self.data += value
agent = '00000000-0000-4000-8000-000000000001'
queue = '00000000-0000-4000-8000-000000000002'
row = {'agentUUID': agent, 'agentName': 'agent-'+agent, 'queueName': 'mnscloud-'+queue,
       'interface': 'PJSIP/test', 'contact': 'user/100@example.invalid', 'penalty': 0, 'state': 'AVAILABLE'}
sock = Socket()
known = b.desired(sock, [row], {})
assert len(known) == 1
row = {**row, 'state': 'PAUSED'}
sock = Socket()
b.desired(sock, [row], known)
assert b'On Break' in sock.data or b'Paused: true' in sock.data
sock = Socket()
assert not b.desired(sock, [], known)
assert b'tier del' in sock.data or b'QueueRemove' in sock.data
row = {**row, 'state': 'LOGGED_OUT'}
assert not b.desired(Socket(), [row], {})
assert b.event_payload({}) is None
if hasattr(b, 'action'):
    event = {'Event': 'AgentConnect', 'MemberName': 'agent-'+agent, 'Queue': 'mnscloud-'+queue, 'DestUniqueid': '123.1'}
else:
    event = {'CC-Action': 'bridge-agent-start', 'CC-Agent': 'agent-'+agent, 'CC-Queue': 'mnscloud-'+queue, 'CC-Member-Session-UUID': '123.1'}
payload = b.event_payload(event)
assert payload == {'agentUUID': agent, 'queueUUID': queue, 'callKey': '123.1', 'kind': 'connected'}
with tempfile.TemporaryDirectory() as tmp:
    b.STATE = Path(tmp) / 'state.json'
    b.save_state(known, [payload])
    assert b.load_state() == (known, [payload])
    assert b.STATE.stat().st_mode & 0o777 == 0o600
print('Phone agent event bridge: OK')

assert b.queue_counters('queue|state|joined_epoch\nmnscloud-test|Waiting|90\nmnscloud-test|Answered|10\n', {'mnscloud-test'}, 100) == {'mnscloud-test': {'waiting': 1, 'longestWait': 10}}

# A local contact event fences a stale AVAILABLE response until the event is acknowledged.
b.BLOCKED.add(agent)
sock = Socket()
b.desired(sock, [{**row, 'state': 'AVAILABLE'}], {})
assert b'Paused: false' not in sock.data and b' Available' not in sock.data
assert b'Paused: true' in sock.data or b'On Break' in sock.data
b.BLOCKED.clear()

# A contact arriving during the desired-state request fences its stale AVAILABLE result.
with tempfile.TemporaryDirectory() as tmp:
    b.STATE = Path(tmp) / 'state.json'
    sock = Socket()
    bridge = b.Bridge(sock)
    bridge.observe = lambda rows: None
    original_api = b.api
    delivered = []
    def fake_api(body=None):
        if body is not None:
            delivered.append(body)
            return []
        if not delivered:
            bridge.record_event(payload)
        return [{**row, 'state': 'AVAILABLE' if not delivered else 'ON_CALL'}]
    b.api = fake_api
    try:
        bridge.sync_once()
        assert bridge.pending == [payload]
        assert b'Paused: false' not in sock.data and b' Available' not in sock.data
        bridge.sync_once()
        assert delivered == [payload] and not bridge.pending
        assert b.load_state()[1] == []
        assert agent not in b.BLOCKED
    finally:
        b.api = original_api
print('Concurrent contact fencing and acknowledgement: OK')

# Queue members without an agent record are reconciled live under their callcenter.conf name.
member = {'agentUUID': None, 'agentName': 'extension-00000000000040008000000000000003', 'queueName': 'mnscloud-'+queue,
          'interface': None, 'contact': '{presence_id=1000@pbx.example.invalid}${sofia_contact(*/1000@pbx.example.invalid)}',
          'penalty': 0, 'state': 'AVAILABLE'}
sock = Socket()
known = b.desired(sock, [member], {})
assert len(known) == 1
assert b'agent set contact extension-00000000000040008000000000000003 {presence_id=1000@pbx.example.invalid}${sofia_contact(*/1000@pbx.example.invalid)}' in sock.data
assert b'tier add mnscloud-'+queue.encode()+b' extension-' in sock.data and b' Available' in sock.data
sock = Socket()
assert not b.desired(sock, [], known)
assert b'agent set status extension-00000000000040008000000000000003 Logged Out' in sock.data and b'tier del' in sock.data
# Other names are never touched.
assert not b.desired(Socket(), [{**member, 'agentName': 'other-1'}], {})
print('Phone agent queue members: OK')

# Codec and caller-ID variables do not introduce whitespace into the ESL contact.
contact = '{presence_id=1001@d.example,sip_cid_type=none,absolute_codec_string=^^:PCMU:PCMA}${sofia_contact(*/1001@d.example)}'
sock = Socket()
assert b.desired(sock, [{**member, 'contact': contact}], {})
assert (' ' + contact + '\n\n').encode() in sock.data
for whitespace in (' ', '\t', '\n', '\r'):
    sock = Socket()
    assert not b.desired(sock, [{**member, 'contact': contact + whitespace}], {})
    assert not sock.data
print('Phone agent codec contact: OK')


def sync_scenario(steps, *, initial=False, sock=None):
    """Run actual synchronization with a fake API, clock and nonblocking wakeup."""
    with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
        stack.enter_context(patch.object(b, 'STATE', Path(tmp) / 'state.json'))
        clock = stack.enter_context(patch.object(b.time, 'monotonic', return_value=100))
        stack.enter_context(patch.object(b.time, 'time', return_value=1000))
        sock = sock if sock is not None else Socket()
        rows = [{**row, 'state': 'AVAILABLE'}, member,
                {**member, 'queueName': 'mnscloud-other'}]
        if initial:
            b.save_state({r['queueName'] + '|' + r['agentName']: r for r in rows}, [])
        bridge = b.Bridge(sock)
        bridge.ready = True
        stack.enter_context(patch.object(bridge, 'observe'))
        index = 0
        frames = []
        def fake_api(body=None):
            offset, error = steps[index]
            clock.return_value = 100 + offset
            if error:
                raise error
            return rows
        def advance(_):
            nonlocal index
            frames.append(sock.data)
            sock.data = b''
            index += 1
            if index == len(steps):
                bridge.stopped.set()
        stack.enter_context(patch.object(b, 'api', side_effect=fake_api))
        stack.enter_context(patch.object(bridge.wakeup, 'wait', side_effect=advance))
        output = stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        bridge.synchronize()
        return frames, output.getvalue().splitlines(), bridge


bad_gateway = b.urllib.error.HTTPError('https://example.invalid/?token=SECRET', 502,
                                      'SECRET response', {'Secret': 'SECRET'}, None)
failing = 'Control plane sync failing (HTTPError 502); keeping last agent state'
paused = 'Control plane sync failed for 60 s; agents paused'
frames, lines, _ = sync_scenario([(0, None), (5, bad_gateway), (10, None), (15, None)])
assert all(b'On Break' not in frame for frame in frames)
assert lines == [failing, 'Control plane sync recovered after 1 failed attempts']

# The deadline is measured from the last success, and each agent is paused once,
# including agents belonging to multiple queues. Recovery resets the grace window.
frames, lines, _ = sync_scenario([(20, None), (25, bad_gateway), (80, bad_gateway),
                                 (81, bad_gateway), (90, bad_gateway), (95, None),
                                 (100, TimeoutError('SECRET')), (156, bad_gateway), (160, None)])
assert all(b'On Break' not in frames[i] for i in (0, 1, 2, 4, 5, 6, 8))
for i in (3, 7):
    assert frames[i].count(b'On Break') == 2
    for name in (row['agentName'], member['agentName']):
        assert frames[i].count(f'agent set status {name} On Break'.encode()) == 1
assert b' Available' in frames[5] and b' Available' in frames[8]
assert lines == [failing, paused, 'Control plane sync recovered after 4 failed attempts',
                 'Control plane sync failing (TimeoutError); keeping last agent state',
                 paused, 'Control plane sync recovered after 2 failed attempts']

# Before the first success, persisted memberships use this bridge's start time.
frames, lines, _ = sync_scenario([(5, bad_gateway), (60, bad_gateway), (61, bad_gateway),
                                 (70, bad_gateway), (75, None)], initial=True)
assert all(b'On Break' not in frames[i] for i in (0, 1, 3, 4))
assert frames[2].count(b'On Break') == 2 and b' Available' in frames[4]
assert lines == [failing, paused, 'Control plane sync recovered after 4 failed attempts']

class BrokenSocket(Socket):
    def sendall(self, value):
        raise BrokenPipeError('SECRET')

frames, lines, bridge = sync_scenario([(0, None)], sock=BrokenSocket())
assert bridge.stopped.is_set() and not frames and not lines
print('Control plane sync grace, transitions, recovery and ESL failure: OK')

# Managed tiers in neither list are removed; callcenter.conf members, tracked members, other
# queues and other names stay.
tiers = ('queue|agent|state|level|position\n'
         'mnscloud-q|extension-stale|Ready|1|1\n'
         'mnscloud-q|agent-legacy|Ready|1|1\n'
         'mnscloud-q|extension-live|Ready|1|1\n'
         'other-q|extension-stale|Ready|1|1\n'
         'mnscloud-q|someone|Ready|1|1\n'
         'mnscloud-q|extension-bad name|Ready|1|1\n+OK\n')
assert b.orphan_tiers(tiers, {'mnscloud-q|agent-legacy', 'mnscloud-q|extension-live'}) == [('mnscloud-q', 'extension-stale')]
assert b.runtime_state([member]) == ([member], None)
assert b.runtime_state({'items': [member]}) == ([member], None)
assert b.runtime_state({'items': [], 'configured': [{'queueName': 'mnscloud-q', 'agentName': 'agent-legacy'}]}) == ([], {'mnscloud-q|agent-legacy'})
with tempfile.TemporaryDirectory() as tmp, patch.object(b, 'STATE', Path(tmp) / 'state.json'), \
        patch.object(b, 'esl_api', return_value=tiers) as listing, \
        contextlib.redirect_stdout(io.StringIO()) as output:
    sock = Socket()
    bridge = b.Bridge(sock, {'password': 'x'})
    bridge.observe = lambda rows: None
    live = {**member, 'agentName': 'extension-live', 'queueName': 'mnscloud-q'}
    with patch.object(b, 'api', return_value={'items': [live], 'configured': [{'queueName': 'mnscloud-q', 'agentName': 'agent-legacy'}]}):
        bridge.sync_once()
    listing.assert_called_once_with({'password': 'x'}, 'callcenter_config tier list')
    assert sock.data.count(b'tier del') == 1 and b'tier del mnscloud-q extension-stale\n' in sock.data
    assert output.getvalue() == 'Removed queue member extension-stale from mnscloud-q: not in the control plane\n'
    # An API without the configured list never prunes (agents loaded only from callcenter.conf).
    sock.data = b''
    with patch.object(b, 'api', return_value={'items': [live]}):
        bridge.sync_once()
    assert b'tier del' not in sock.data and listing.call_count == 1
print('Phone agent orphan tiers: OK')
