#!/usr/bin/env python3
import json,re,sys,pathlib
src=pathlib.Path(sys.argv[1]); dst=src.with_suffix('.retimed.cast')
lines=src.read_text().splitlines(); header=json.loads(lines[0]); header.update(width=110,height=30)
out=[json.dumps(header)]; previous=0.; new=0.; text=[]
for line in lines[1:]:
    ev=json.loads(line); new+=min(ev[0]-previous,1.5); previous=ev[0]; ev[0]=round(new,6)
    out.append(json.dumps(ev))
    if ev[1]=='o': text.append(ev[2])
dst.write_text('\n'.join(out)+'\n')
raw=re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]','', ''.join(text)).replace('\r','')
src.with_suffix('.txt').write_text(raw)
print(json.dumps({'original_seconds':previous,'playback_seconds':new,'retimed':str(dst)}))
