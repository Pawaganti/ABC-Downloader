from importlib import metadata
from pathlib import Path
import json,subprocess,sys
root=Path(__file__).resolve().parents[1]
def emit(title,files):
    print('\n-----',title,'-----')
    for file in files:
        if file.is_file() and file.stat().st_size<200000:
            print(file.name)
            print(file.read_text(errors='replace'))
with (root/'Resources/Licenses/Parser-dependencies.txt').open('w') as sys.stdout:
    emit('Python '+sys.version.split()[0], [Path(sys.base_prefix)/'lib/python3.12/LICENSE.txt'])
    for d in sorted(metadata.distributions(),key=lambda x:x.name.lower()):
        if d.name.lower().startswith(('pyobjc','pillow','cryptography')):continue
        prefix=d.name.replace('_','-')
        emit(f'{prefix} {d.version} https://pypi.org/project/{prefix}/{d.version}/',
             (Path(d.locate_file(f)) for f in (d.files or []) if '.dist-info/' in str(f) and f.name.upper().startswith(('LICENSE','COPYING','NOTICE'))))
    data=subprocess.check_output(['go','list','-deps','-f','{{if .Module}}{{.Module.Path}} {{.Module.Version}} {{.Module.Dir}}{{end}}','./cmd/pan-engine'],cwd=root/'Parser/pan',text=True)
    for row in sorted(set(data.splitlines())):
        if not row or row.startswith('pandl '):continue
        module,ver,loc=row.split(' ',2)
        emit(f'{module}@{ver} https://pkg.go.dev/{module}@{ver}', (f for f in Path(loc).iterdir() if f.name.upper().startswith(('LICENSE','COPYING','NOTICE'))))
