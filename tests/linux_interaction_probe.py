"""Tatsächliche X11-Eingabe in Quick und Übergabe in das Hauptfenster."""
import ctypes as c
import json
import os
from pathlib import Path
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid


def main():
    x=c.CDLL('libX11.so.6');xt=c.CDLL('libXtst.so.6')
    x.XOpenDisplay.restype=c.c_void_p
    x.XDefaultRootWindow.argtypes=[c.c_void_p];x.XDefaultRootWindow.restype=c.c_ulong
    x.XQueryTree.argtypes=[c.c_void_p,c.c_ulong,c.POINTER(c.c_ulong),c.POINTER(c.c_ulong),c.POINTER(c.POINTER(c.c_ulong)),c.POINTER(c.c_uint)]
    x.XGetGeometry.argtypes=[c.c_void_p,c.c_ulong,c.POINTER(c.c_ulong),c.POINTER(c.c_int),c.POINTER(c.c_int),c.POINTER(c.c_uint),c.POINTER(c.c_uint),c.POINTER(c.c_uint),c.POINTER(c.c_uint)]
    x.XSetInputFocus.argtypes=[c.c_void_p,c.c_ulong,c.c_int,c.c_ulong]
    x.XStringToKeysym.argtypes=[c.c_char_p];x.XStringToKeysym.restype=c.c_ulong
    x.XKeysymToKeycode.argtypes=[c.c_void_p,c.c_ulong];x.XKeysymToKeycode.restype=c.c_uint
    x.XFlush.argtypes=[c.c_void_p];x.XFree.argtypes=[c.c_void_p]
    xt.XTestFakeKeyEvent.argtypes=[c.c_void_p,c.c_uint,c.c_int,c.c_ulong]
    xt.XTestFakeMotionEvent.argtypes=[c.c_void_p,c.c_int,c.c_int,c.c_int,c.c_ulong]
    xt.XTestFakeButtonEvent.argtypes=[c.c_void_p,c.c_uint,c.c_int,c.c_ulong]
    display=x.XOpenDisplay(None);assert display
    def key(name,down):xt.XTestFakeKeyEvent(display,x.XKeysymToKeycode(display,x.XStringToKeysym(name.encode())),down,0);x.XFlush(display)
    def root_windows():
        parent=c.c_ulong();root=c.c_ulong();items=c.POINTER(c.c_ulong)();count=c.c_uint()
        x.XQueryTree(display,x.XDefaultRootWindow(display),c.byref(root),c.byref(parent),c.byref(items),c.byref(count))
        found=[]
        for index in range(count.value):
            xx=c.c_int();yy=c.c_int();w=c.c_uint();h=c.c_uint();border=c.c_uint();depth=c.c_uint()
            if x.XGetGeometry(display,items[index],c.byref(root),c.byref(xx),c.byref(yy),c.byref(w),c.byref(h),c.byref(border),c.byref(depth)):
                found.append((items[index],xx.value,yy.value,w.value,h.value))
        x.XFree(items)
        return found

    def region_has_contrast(window,crop):
        pixels = region_pixels(window, crop)
        return max(pixels)-min(pixels)>100

    def region_pixels(window, crop):
        result=subprocess.run(
            ['import','-window',str(window),'-crop',crop,'-depth','8','gray:-'],
            check=True,capture_output=True,timeout=3,
        )
        return result.stdout

    def configuration_file_children(parent_pid):
        found = []
        proc = Path('/proc')
        if not proc.is_dir():
            return found
        for entry in proc.iterdir():
            if not entry.name.isdigit():
                continue
            child_pid = int(entry.name)
            if child_pid == parent_pid:
                continue
            try:
                stat = (entry / 'stat').read_text(encoding='ascii', errors='ignore')
                fields = stat[stat.rfind(')') + 2:].split()
                ppid, pgid = int(fields[1]), int(fields[2])
                if ppid != parent_pid and pgid != parent_pid:
                    continue
                cmdline = (entry / 'cmdline').read_bytes().split(b'\x00')
            except (OSError, ValueError, IndexError):
                continue
            if b'--configuration-file' in cmdline:
                found.append(child_pid)
        return found

    with (
        tempfile.TemporaryDirectory(prefix='favenio-input-probe-') as directory,
        tempfile.TemporaryDirectory(prefix='fv-', dir=os.environ.get('XDG_RUNTIME_DIR')) as runtime_dir,
    ):
        root=Path(directory);runtime=Path(runtime_dir);handoff_tmp=root/'tmp';handoff_tmp.mkdir(mode=0o700);fixture=root/'fixture';fixture.mkdir()
        for name in ['needle-first.txt ','needle-second.txt','other.txt']:(fixture/name).write_text('example\n')
        quick_only = '--quick-restart-only' in sys.argv[2:]
        environment=dict(
            os.environ, XDG_RUNTIME_DIR=str(runtime), TMPDIR=str(handoff_tmp),
            GTK_A11Y='none' if quick_only else 'atspi', FAVENIO_LANG='en',
        )
        delayed = '--delayed-quick-cancel' in sys.argv[2:]
        if delayed:
            python = root / 'delayed-python'
            python.write_text('''#!/usr/bin/python3
import os, signal, subprocess, sys, time
from pathlib import Path

root = Path(__file__).parent
cancelled = root / 'cancelled'
if 'needle' not in sys.argv[1:] or '--search-report' not in sys.argv or cancelled.exists():
    os.execv(sys.executable, [sys.executable, *sys.argv[1:]])

def wait_to_exit(signum, frame):
    cancelled.touch()
    while root.is_dir() and not (root / 'release').exists():
        time.sleep(0.01)
    if root.is_dir():
        (root / 'finished').touch()
    sys.exit(0)

signal.signal(signal.SIGTERM, wait_to_exit)
result = subprocess.run([sys.executable, *sys.argv[1:]])
if result.returncode:
    sys.exit(result.returncode)
while True:
    signal.pause()
''')
            python.chmod(0o700)
            environment['FAVENIO_PYTHON'] = str(python)
        log=(root/'app.log').open('wb')
        require_scope='--require-scope' in sys.argv[2:]
        executable = Path(sys.argv[1]).resolve()
        if delayed and executable.name == 'launch':
            executable = executable.with_name('favenio')
        command=[str(executable),'--quick']+([] if require_scope else ['--directory',str(fixture)])
        process=subprocess.Popen(command,cwd=fixture,env=environment,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
        try:
            required_width=680 if require_scope else 700
            window=None;deadline=time.monotonic()+8
            while not window and time.monotonic()<deadline:
                parent=c.c_ulong();returned_root=c.c_ulong();items=c.POINTER(c.c_ulong)();count=c.c_uint()
                x.XQueryTree(display,x.XDefaultRootWindow(display),c.byref(returned_root),c.byref(parent),c.byref(items),c.byref(count))
                for i in range(count.value):
                    xx=c.c_int();yy=c.c_int();w=c.c_uint();h=c.c_uint();border=c.c_uint();depth=c.c_uint()
                    x.XGetGeometry(display,items[i],c.byref(returned_root),c.byref(xx),c.byref(yy),c.byref(w),c.byref(h),c.byref(border),c.byref(depth))
                    if w.value==required_width and h.value>=(300 if require_scope else 600):window=items[i]
                x.XFree(items);time.sleep(.05)
            assert window,(root/'app.log').read_text()
            if require_scope:
                x.XSetInputFocus(display,window,1,0)
                xt.XTestFakeMotionEvent(display,-1,180,100,0)
                xt.XTestFakeButtonEvent(display,1,1,0);xt.XTestFakeButtonEvent(display,1,0,0);x.XFlush(display)
                key('Control_L',1);key('a',1);key('a',0);key('Control_L',0)
                for char in str(fixture):
                    name={'/':'slash','-':'minus','_':'underscore'}.get(char,char)
                    key(name,1);key(name,0)
                xt.XTestFakeMotionEvent(display,-1,400,242,0)
                xt.XTestFakeButtonEvent(display,1,1,0);xt.XTestFakeButtonEvent(display,1,0,0);x.XFlush(display)
                time.sleep(.3)
                x.XQueryTree(display,x.XDefaultRootWindow(display),c.byref(returned_root),c.byref(parent),c.byref(items),c.byref(count))
                for i in range(count.value):
                    xx=c.c_int();yy=c.c_int();w=c.c_uint();h=c.c_uint();border=c.c_uint();depth=c.c_uint()
                    x.XGetGeometry(display,items[i],c.byref(returned_root),c.byref(xx),c.byref(yy),c.byref(w),c.byref(h),c.byref(border),c.byref(depth))
                    if w.value==700 and h.value>=600:window=items[i]
                x.XFree(items)
            x.XSetInputFocus(display,window,1,0)
            xt.XTestFakeMotionEvent(display,-1,150,28,0)
            xt.XTestFakeButtonEvent(display,1,1,0);xt.XTestFakeButtonEvent(display,1,0,0);x.XFlush(display)
            for char in 'needle':key(char,1);key(char,0)
            deadline=time.monotonic()+6
            while not region_has_contrast(window,'110x55+18+192'):
                assert time.monotonic()<deadline,'Quick search must show the first result before selection'
                time.sleep(.05)
            key('Control_L',1);key('a',1);key('a',0);key('Control_L',0)
            key('BackSpace',1);key('BackSpace',0)
            cleared_endpoint = runtime / 'org.favenio.Main.search-control.v1.sock'
            def assert_no_unwanted_handoff():
                assert process.poll() is None, 'Quick exited unexpectedly'
                assert not cleared_endpoint.exists(), 'A cleared search must not open the main app'
                assert not list(handoff_tmp.glob('favenio-quick-handoff-*')), 'A cleared search must not write a handoff file'
                assert not configuration_file_children(process.pid), 'A cleared search must not spawn --configuration-file'

            key('Control_L',1);key('Return',1);key('Return',0);key('Control_L',0)
            deadline=time.monotonic()+6
            if delayed:
                while not (root / 'cancelled').exists():
                    assert time.monotonic() < deadline, 'The running engine must receive cancel'
                    time.sleep(.01)
                while region_has_contrast(window,'110x55+18+192'):
                    assert time.monotonic()<deadline,'Clearing the query must remove the results'
                    time.sleep(.05)
                _, _, _, width, height = next(item for item in root_windows() if item[0] == window)
                footer = f'{width - 24}x24+12+{height - 36}'
                cleared = region_pixels(window, footer)
                (root / 'release').touch()
                time.sleep(.3)
                assert (root / 'finished').exists(), 'The delayed engine must exit after clear'
                assert region_pixels(window, footer) == cleared, 'An obsolete run changed the cleared footer'
                assert not region_has_contrast(window,'110x55+18+192'), 'An obsolete run restored cleared results'
                assert_no_unwanted_handoff()
            else:
                time.sleep(.2)
                assert_no_unwanted_handoff()
                while region_has_contrast(window,'110x55+18+192'):
                    assert time.monotonic()<deadline,'Clearing the query must remove the results'
                    time.sleep(.05)
                assert_no_unwanted_handoff()
            for char in 'needle':key(char,1);key(char,0)
            deadline=time.monotonic()+6
            while not region_has_contrast(window,'110x55+18+192'):
                assert time.monotonic()<deadline,'Repeating the cleared query must start a new search'
                time.sleep(.05)
            assert_no_unwanted_handoff()
            if quick_only:
                print('GTK QUICK RESTART OK: search, clear, repeat' + (', delayed engine exit' if delayed else ''))
                return
            xt.XTestFakeMotionEvent(display,-1,120,204,0)
            xt.XTestFakeButtonEvent(display,1,1,0);xt.XTestFakeButtonEvent(display,1,0,0);x.XFlush(display)
            evidence=os.environ.get('FAVENIO_EVIDENCE_DIR')
            if evidence:
                Path(evidence).mkdir(parents=True,exist_ok=True)
                subprocess.run(['import','-window',str(window),str(Path(evidence)/'quick-search.png')],check=True,timeout=5)
            assert_no_unwanted_handoff()
            key('Control_L',1);key('Return',1);key('Return',0);key('Control_L',0)
            endpoint=runtime/'org.favenio.Main.search-control.v1.sock'
            deadline=time.monotonic()+10
            while not endpoint.exists() and time.monotonic()<deadline:time.sleep(.05)
            assert list(handoff_tmp.glob('favenio-quick-handoff-*')), 'Legitimate handoff must use isolated TMPDIR'
            def call(operation,**fields):
                request=dict(version=1,id=str(uuid.uuid4()),deadline=time.time()+8,operation=operation,**fields)
                with socket.socket(socket.AF_UNIX) as stream:
                    stream.settimeout(9);stream.connect(str(endpoint));data=json.dumps(request).encode();stream.sendall(struct.pack('!I',len(data))+data)
                    def read(size):
                        data=b''
                        while len(data)<size:
                            chunk=stream.recv(size-len(data));assert chunk;data+=chunk
                        return data
                    size=struct.unpack('!I',read(4))[0];return json.loads(read(size))
            deadline=time.monotonic()+10
            while time.monotonic()<deadline:
                state=call('status')['status']
                if state['state']=='completed':break
                time.sleep(.05)
            assert state['count']==2,state
            config=call('configuration')['configuration'];assert config['pattern']=='needle',config
            captured=call('captureRecording',runID=state['runID']);assert 'error' not in captured,captured
            assert len(captured['recording']['selection'])==1,captured
            if evidence:
                subprocess.run(['import','-window','root',str(Path(evidence)/'handoff-main.png')],check=True,timeout=5)
            from linux_accessibility_probe import (
                Atspi, activate, click, descendants, find_window, native_window, screenshot,
                view, wait_for, window as gtk_window,
            )
            Atspi.init()
            frame = view("Favenio")
            main_window = int(native_window("Favenio"))

            def preview_result(name):
                click(view(name, frame))
                key('space',1);key('space',0)
                gtk_window(name)
                preview = int(native_window(name))
                x.XSetInputFocus(display,preview,1,0)
                key('space',1);key('space',0)
                wait_for(lambda: not find_window(name), "Space must close the focused preview")
                x.XSetInputFocus(display,main_window,1,0)

            def copied_path():
                return subprocess.run(
                    ['xclip','-selection','clipboard','-o'], timeout=3,
                    capture_output=True, text=True, check=False,
                ).stdout

            preview_result("needle-first.txt ")
            key('Control_L',1);key('c',1);key('c',0);key('Control_L',0)
            wait_for(lambda: copied_path() == str(fixture/'needle-first.txt '),
                     "Copied paths must preserve trailing spaces")

            click(view("List", frame))
            for name in ['Home','Down','Return']:key(name,1);key(name,0)
            view("Thumbnails", frame)
            preview_result("needle-first.txt ")
            click(view("Thumbnails", frame))
            for name in ['Home','Return']:key(name,1);key(name,0)
            view("List", frame)
            opened_before={window for window,*_ in root_windows()}
            click(view("needle-second.txt", frame), button="3")
            menu = wait_for(
                lambda: next((item for item in reversed(root_windows())
                              if item[0] not in opened_before and item[3]>=160 and 220<=item[4]<=590),None),
                "Right-click must open the result context menu",
            )
            menu_window,_,_,width,height=menu
            crop=f'{width-36}x{height//2}+18+{height//4}'
            wait_for(lambda: region_has_contrast(menu_window,crop),
                     "The context menu must show contrasting action labels")
            if evidence:
                subprocess.run(['import','-window',str(menu_window),str(Path(evidence)/'result-context.png')],check=True,timeout=5)
            # Das Menü fokussiert zuerst „Open“. „Copy Path“ ist die sechste Aktion.
            for item in ['Tab']*5+['Return']:key(item,1);key(item,0)
            wait_for(lambda: copied_path() == str(fixture/'needle-second.txt'),
                     "Copy Path must use the right-clicked result")

            # Das ausgewählte Sortierlabel liegt in derselben Leiste wie die Sortierrichtung.
            def sort_control(name):
                marker = view("Ascending", frame).get_component_iface().get_extents(Atspi.CoordType.WINDOW)
                for node in descendants(frame):
                    if node.get_name()!=name or not node.get_state_set().contains(Atspi.StateType.SHOWING):
                        continue
                    component = node.get_component_iface()
                    if component is not None:
                        area = component.get_extents(Atspi.CoordType.WINDOW)
                        if area.width > 0 and area.x < marker.x and abs(area.y-marker.y) < marker.height:
                            return node
                return None

            current = "Name"
            for sort_index, name in [(6,"Dimensions"), (7,"Finder Tags"), (8,"Finder Comment"),
                                     (9,"Arrival Order"), (0,"Name")]:
                before=call('results',runID=state['runID'],offset=0,limit=128)
                click(wait_for(lambda: sort_control(current), f"Sort control missing: {current}"))
                for item in ['Home']+['Down']*sort_index+['Return']:key(item,1);key(item,0)
                wait_for(lambda: sort_control(name), f"Sort option was not selected: {name}")
                page=call('results',runID=state['runID'],offset=0,limit=128)
                assert 'error' not in page and len(page['hits'])==2,page
                assert page['generation']!=before['generation'],f'Sort option {name} must change the projection'
                current = name

            activate("Edit…", frame)
            dialog = gtk_window("Additional Criteria")
            caps=call('capabilities')
            blocked=call('configure',configuration=dict(pattern='other',root=str(fixture),options=[]),runtimeID=caps['runtimeID'],windowID=caps['windowID'])
            assert blocked.get('error',{}).get('code')=='busy',blocked
            activate("+ Condition", dialog)
            value = wait_for(
                lambda: next((node for node in descendants(dialog)
                              if node.get_editable_text_iface() is not None
                              and node.get_state_set().contains(Atspi.StateType.SHOWING)),None),
                "Criterion value entry missing",
            )
            click(value)
            for char in 'needle':key(char,1);key(char,0)
            wait_for(lambda: Atspi.Text.get_text(value.get_text_iface(),0,-1)=='needle',
                     "Criterion value was not entered")
            screenshot("Additional Criteria", "criteria-editor.png")
            activate("Apply", dialog)
            wait_for(lambda: not find_window("Additional Criteria"), "Criteria editor did not apply the rule")
            edited=call('configuration')['configuration']
            criteria=[item['value'] for item in edited['options'] if item['name']=='criteria']
            assert criteria and json.loads(criteria[0])['root']['children'][0]['value']=='needle',edited

            if require_scope:assert config.get('roots',[config.get('root')])==[str(fixture)],config
            print('X11 INPUT OK: Quick search and handoff, selection, Space preview open/close, exact clipboard path, visible context menu and copy action, sort projection, criteria editor')
        finally:
            try:os.killpg(process.pid,signal.SIGTERM)
            except ProcessLookupError:pass
            try:process.wait(timeout=5)
            except subprocess.TimeoutExpired:os.killpg(process.pid,signal.SIGKILL);process.wait()
            log.close()
            if os.environ.get('FAVENIO_EVIDENCE_DIR'):
                target=Path(os.environ['FAVENIO_EVIDENCE_DIR']);target.mkdir(parents=True,exist_ok=True)
                (target/'interaction-app.log').write_bytes((root/'app.log').read_bytes())


if __name__=='__main__':main()
