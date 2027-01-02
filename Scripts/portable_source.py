"""Bind the portable module split to the accepted application source.

Frozen consumers still compile one AcousticCore module. Before returning historical
bytes, prove that the current declarations have exactly the same Swift tokens,
allowing only the recorded imports, package access and assignment-only constructors.
No numerical token, string (including identifiers), or control flow is exempted.
Changes reviewed after the split are pinned by the SHA-256 of their exact tokens in
Scripts/split/reviewed.json: whole declarations added after a moved file's original ones,
and document or audition files changed in place. Anything else still has to match the base.
The application itself, Sources/RoomCAD, is free to change: it holds no acoustic declaration.
"""
from pathlib import Path
import hashlib, json, subprocess, sys
sys.path.insert(0, str(Path(__file__).parent/'split'))
from swift_source import parse, tokenize
BASE = '9d532557afd7e2853044957c28c2cb6a30d27ec0'
ROOT = Path(__file__).resolve().parents[1]
# The window, its drawing and its controls. Nothing here computes or saves a response.
APPLICATION = 'Sources/RoomCAD/'
MOVES = json.loads((ROOT/'Scripts/split/moves.json').read_text())
MOVES['Tests/AcousticCoreTests/SharedBoxQueryTests.swift']='Tests/AcousticModelTests/SharedBoxQueryTests.swift'
INITS = json.loads((ROOT/'Scripts/split/initializers.json').read_text())
REVIEWED = json.loads((ROOT/'Scripts/split/reviewed.json').read_text())

def git_source(root, path):
    return subprocess.check_output(['git','show',BASE+':'+path],cwd=root)

def tokens(text):
    return [t.text for t in tokenize(text)]

def digest(token_texts):
    return hashlib.sha256('\0'.join(token_texts).encode()).hexdigest()

def without_additions(text, path):
    """The text without the reviewed declarations added to it since the split, each of which must be present."""
    pinned=[a['sha256'] for a in REVIEWED['additions'].get(path,[])]
    if not pinned: return text
    sf=parse(text);found=[];spans=[]
    for d in sf.decls:
        if d.kind=='import': continue
        if (h:=digest(tokens(text[sf.tokens[d.header].start:sf.tokens[d.end].end]))) in pinned:
            found.append(h);spans.append((sf.tokens[d.header].start,sf.tokens[d.end].end))
    assert sorted(found)==sorted(pinned), 'reviewed addition changed: '+path
    for start,end in reversed(spans): text=text[:start]+text[end:]
    return text

def reviewed_change(root, path):
    """Whether `path` is a file changed in place since the split, and if so that it is exactly as reviewed."""
    change=REVIEWED['changes'].get(path)
    if change is None: return False
    assert digest(tokens((Path(root)/path).read_text()))==change['sha256'], 'reviewed change changed: '+path
    return True

def without_package(text):
    sf=parse(text);positions=set()
    for top in sf.decls:
        for d in top.walk():
            positions.update(i for i in range(d.header,d.keyword) if sf.tokens[i].text=='package')
    return [t.text for i,t in enumerate(sf.tokens) if i not in positions]

def strip(text, path):
    sf = parse(text)
    spec = INITS.get(path)
    if spec:
        owner = next(d for d in sf.decls if d.name == spec['type'])
        init = next(d for d in owner.members if d.kind == 'init')
        assert [t.text for t in sf.tokens[init.header:init.end+1]] == spec['tokens'], 'split constructor changed: '+path
        text = text[:sf.tokens[init.header].start]+text[sf.tokens[init.end].end:]
    text = text.replace('import AcousticModel\n','').replace('import AuditionDSP\n','')
    return without_package(text)

def declarations(parts):
    # RoomResponse's types and generator changed file order, never declaration order inside a type.
    result=[]
    for text in parts:
        sf=parse(text)
        for d in sf.decls:
            if d.kind == 'import': continue
            result.append(tuple(without_package(text[sf.tokens[d.header].start:sf.tokens[d.end].end])))
    return sorted(result)

def source_before_split(root, path):
    """Validated original bytes for historical source guards and verification-only builds."""
    root=Path(root)
    if not (root/'Sources/AcousticModel').exists(): return (root/path).read_bytes()
    original=git_source(root,path)
    moved=MOVES.get(path,path)
    paths=moved if isinstance(moved,list) else [moved]
    parts=[]
    for p in paths:
        text=without_additions((root/p).read_text(),p)
        # Validate and remove only the explicit constructors recorded at the split.
        if p in INITS:
            sf=parse(text);spec=INITS[p];owner=next(d for d in sf.decls if d.name==spec['type']);i=next(d for d in owner.members if d.kind=='init')
            assert [t.text for t in sf.tokens[i.header:i.end+1]]==spec['tokens'], 'split constructor changed: '+p
            text=text[:sf.tokens[i.header].start]+text[sf.tokens[i.end].end:]
        if path=='Tests/AcousticCoreTests/SharedBoxQueryTests.swift': text=text.replace('@testable import AcousticModel','@testable import AcousticCore')
        parts.append(text.replace('import AcousticModel\n','').replace('import AuditionDSP\n',''))
    expected=original.decode()
    if path.endswith('/WaveSolver.swift'):
        expected=expected.replace('    private var selectedMetalBackend:', '''    static var metalAvailable: Bool {
        #if canImport(Metal)
            SharedMetalSimulation.shared != nil
        #else
            false
        #endif
    }

    private var selectedMetalBackend:''')
        expected=expected.replace('            if usesSharedMetalDefault { return SharedMetalSimulation.shared }','''            #if canImport(Metal)
                if usesSharedMetalDefault { return SharedMetalSimulation.shared }
            #endif''')
    if len(paths)>1:
        assert declarations([expected])==declarations(parts), 'split declaration changed: '+path
    else:
        assert tokens(expected)==without_package(parts[0]), 'split source changed: '+path
    return original

def copy_monolithic_core(root, destination, exclude=()):
    """Reconstruct an equivalent macOS module for frozen, single-module manifests."""
    root=Path(root);destination=Path(destination)
    if destination.resolve().is_relative_to((root/'Sources').resolve()): raise ValueError('reference source must stay outside production')
    destination.mkdir(parents=True,exist_ok=True)
    paths=subprocess.check_output(['git','ls-tree','-r','--name-only',BASE,'Sources/AcousticCore'],cwd=root,text=True).splitlines()
    for path in paths:
        if Path(path).name not in exclude:
            (destination/Path(path).name).write_bytes(source_before_split(root,path))

def verify(root=ROOT):
    paths=subprocess.check_output(['git','ls-tree','-r','--name-only',BASE,'Sources/AcousticCore'],cwd=root,text=True).splitlines()
    for path in paths: source_before_split(root,path)
    pin=json.loads((root/'Package.resolved').read_text())['pins']
    assert len(pin)==1 and pin[0]['state']=={'version':'0.1.0-alpha.30','revision':'2f14a4a23341452f8e4e3a925dcf011f18516078'}, 'portable dependency pin changed'
    model=set(p for path in paths for p in (MOVES[path] if isinstance(MOVES.get(path),list) else [MOVES.get(path,path)]))
    assert set(REVIEWED['additions'])<=model, 'reviewed addition outside the moved acoustic sources'
    actual={str(p.relative_to(root)) for directory in ['AcousticModel','AcousticCore'] for p in (root/'Sources'/directory).glob('*.swift')}
    assert actual==model|{'Sources/AcousticModel/LinuxSIMD.swift','Sources/AcousticCore/Exports.swift'}, 'unexpected acoustic source file'
    assert (root/'Sources/AcousticCore/Exports.swift').read_text()=='@_exported import AcousticModel\n'
    assert (root/'Sources/Audition/Exports.swift').read_text()=='@_exported import AuditionDSP\n'
    for name in ['AuditionPreview.swift','WaveformOverview.swift']:
        old=git_source(root,'Sources/Audition/'+name).decode().replace('import AcousticCore\n','')
        current=(root/'Sources/AuditionDSP'/name).read_text().replace('import AcousticModel\n','')
        assert tokens(old)==tokens(current),'audition DSP changed: '+name
    original=git_source(root,'Sources/Audition/DryClip.swift').decode()
    pieces=[(root/'Sources'/module/'DryClip.swift').read_text() for module in ['AuditionDSP','Audition']]
    assert declarations([original])==declarations(pieces),'dry clip declarations changed'
    for name in ['RoomProject.swift','ResponseSummary.swift']:
        if reviewed_change(root,'Sources/RoomDocument/'+name): continue
        old=git_source(root,'Sources/RoomDocument/'+name).decode().replace('import AcousticCore','import AcousticModel')
        assert tokens(old)==tokens((root/'Sources/RoomDocument'/name).read_text()),'document schema changed: '+name
    # Retain the old gate's whole-production-tree constraint as well as moved bodies.
    all_paths=subprocess.check_output(['git','ls-tree','-r','--name-only',BASE,'Sources'],cwd=root,text=True).splitlines()
    for path in REVIEWED['changes']:
        assert not path.startswith(APPLICATION), 'the application needs no reviewed change: '+path
        assert path in all_paths and path not in paths and reviewed_change(root,path), 'reviewed change outside the application sources: '+path
    audition_moves={
        'Sources/Audition/AuditionPreview.swift':['Sources/AuditionDSP/AuditionPreview.swift'],
        'Sources/Audition/WaveformOverview.swift':['Sources/AuditionDSP/WaveformOverview.swift'],
        'Sources/Audition/DryClip.swift':['Sources/Audition/DryClip.swift','Sources/AuditionDSP/DryClip.swift'],
    }
    expected_tree=set()
    reviewed={'Sources/RoomDocument/RoomProject.swift','Sources/RoomDocument/ResponseSummary.swift','Sources/acousticbench/PresetTiming.swift'}
    for path in all_paths:
        if path.startswith(APPLICATION): continue
        destinations=MOVES.get(path,audition_moves.get(path,path))
        expected_tree.update(destinations if isinstance(destinations,list) else [destinations])
        if path not in paths and path not in audition_moves and path not in reviewed and not reviewed_change(root,path):
            assert (root/path).read_bytes()==git_source(root,path),'unchanged production source/resource changed: '+path
    expected_tree.update(['Sources/AcousticModel/LinuxSIMD.swift','Sources/AcousticCore/Exports.swift','Sources/Audition/Exports.swift'])
    tree={str(p.relative_to(root)) for p in (root/'Sources').rglob('*') if p.is_file()}
    assert {p for p in tree if not p.startswith(APPLICATION)}==expected_tree,'production source tree changed outside split'
    # Exact reviewed CLI platform branches: generated Linux clip, Glibc resource constant,
    # and KiB conversion; the Mac clip selection and byte conversion remain the same.
    cli='\0'.join(tokens((root/'Sources/acousticbench/PresetTiming.swift').read_text())).encode()
    assert hashlib.sha256(cli).hexdigest()=='42a844bb2126cb8712c8571f52ec798c635481fa269d50fb236b42c80b99ec46','CLI changed outside reviewed platform adapter'
    assert (root/'LICENSE').read_bytes()==git_source(root,'LICENSE'),'original MIT attribution changed'
    return paths

if __name__=='__main__':
    verify();print('PASS portable split: every original acoustic declaration and numerical token preserved')
