"""Bounded subprocess checks: never let a FIFO regression hang the suite."""
import json, os, pathlib, select, subprocess, sys, tempfile, time
results=[]
for mode in ('source', 'journal', 'resumed-source', 'completed-target'):
    with tempfile.TemporaryDirectory(prefix='OpenCommander-SpecialFile-', dir='/private/tmp') as root:
        child=subprocess.Popen([sys.argv[1], root, mode], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if not select.select([child.stdout], [], [], 10)[0]:
            child.kill(); raise AssertionError('fixture setup did not finish')
        ready=child.stdout.readline().strip()
        assert ready.startswith('READY '), ready
        started=time.monotonic(); blocked=False
        try:
            out,err=child.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            blocked=True
            # Release only this child's own FIFO. A writer opening successfully
            # also proves that the reader was stuck in open before type checking.
            fd=os.open(ready[6:], os.O_WRONLY|os.O_NONBLOCK); os.close(fd)
            out,err=child.communicate(timeout=5)
        row=dict(mode=mode, blocked=blocked, exit=child.returncode,
                 seconds=round(time.monotonic()-started,3), output=out.strip(), error=err.strip())
        results.append(row)
        assert child.returncode==0 and 'REFUSED ' in out, row
print(json.dumps(results, indent=2))
if any(x['blocked'] for x in results): sys.exit(1)
print('PASS FIFO sources, resumed sources, journals and published targets refused without waiting for a writer')
