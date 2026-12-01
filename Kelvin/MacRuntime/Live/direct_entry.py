"""Internal child of intel_direct_launch; explicit, temporary provider session."""
import argparse
import asyncio
import os
from pathlib import Path
import sys
from direct_runtime import serve_direct

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('runtime',type=Path)
    for key in ('provider-key-file','token-file','cert','private-key','model','voice','bind'):p.add_argument('--'+key,required=True)
    p.add_argument('--provider',choices=('openai','gemini'),required=True);p.add_argument('--port',type=int,required=True);p.add_argument('--allow-images',action='store_true');a=p.parse_args()
    root=a.runtime.resolve(strict=True)
    for key,subdir in [('HOME','isolated-home'),('NEKO_STORAGE_SELECTED_ROOT','selected-storage'),('NEKO_STORAGE_ANCHOR_ROOT','anchor-storage')]:
        if Path(os.environ.get(key,'')).resolve()!=root/subdir:raise RuntimeError('Isolated environment required')
    if a.provider=='openai':sys.path.insert(0,str(root/'source'))
    os.chdir(root/'source')
    # Upstream can print transcript and errors containing sensitive information.
    # Suppress console output in live mode; upstream file logging is still
    # contained by the temporary data roots, not by an OS sandbox.
    with open(os.devnull,'w') as sink:
        os.dup2(sink.fileno(),1);os.dup2(sink.fileno(),2)
    try:asyncio.run(serve_direct(a))
    except KeyboardInterrupt:pass
