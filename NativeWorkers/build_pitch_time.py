#!/usr/bin/env python3
"""Build the pinned, Float32-safe Rubber Band subprocess without runtime Homebrew dependencies."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile

ROOT=Path(__file__).resolve().parent.parent
BUILD=ROOT/'NativeWorkers/build_pitch_time'
SOURCE_SHA='24300f48a8014b7c863b573a9647e61b1b19b37875e2cdd92005e64c6424d266'
UPSTREAM_COMMIT='1d95888bec3ae0a17c0c4af791810d5a63f6bc35'
VERSION='4.0.0+automix.1'

def main():
    BUILD.mkdir(parents=True,exist_ok=True)
    archive=BUILD/'rubberband-4.0.0.tar.gz'
    if not archive.exists():
        subprocess.run(['curl','--fail','--location','--max-time','120','https://codeload.github.com/breakfastquay/rubberband/tar.gz/refs/tags/v4.0.0','-o',str(archive)],check=True)
    assert hashlib.sha256(archive.read_bytes()).hexdigest()==SOURCE_SHA,'Upstream source digest mismatch'
    with tarfile.open(archive) as source:source.extractall(BUILD,filter='data')
    source=BUILD/'rubberband-4.0.0';main=source/'main/main.cpp';code=main.read_text()
    needle='    sndfileOut = sf_open(fileNameOut, SFM_WRITE, &sfinfoOut) ;'
    assert code.count(needle)==1
    code=code.replace(needle,'    const bool floatOutput = (sfinfoOut.format & SF_FORMAT_SUBMASK) == SF_FORMAT_FLOAT;\n'+needle)
    needle='if (ignoreClipping) { // i.e. just clamp, don\'t bail out'
    assert code.count(needle)==1
    code=code.replace(needle,'if (floatOutput) { /* Preserve floating headroom; application QC owns gain. */ }\n                        else '+needle)
    code=code.replace('if (value > 1.f) value = 1.f;','if (!floatOutput && value > 1.f) value = 1.f;').replace('if (value < -1.f) value = -1.f;','if (!floatOutput && value < -1.f) value = -1.f;')
    # Keep the processing/control block near 21 ms at high sample rates too.
    code=code.replace('const int bs = 1024;', 'const int bs = std::max(1024, int(lrint(sfinfo.samplerate * (1024.0 / 48000.0))));')
    # Dynamic ratios affect the analysis window already queued by R3. Schedule
    # source-frame controls after its analysis delay and the CLI's input block.
    needle='if (nextFreqFrame <= countIn) {'
    assert code.count(needle)==1
    code=code.replace(needle,'const size_t controlDelay = ts.getStartDelay() + bs;\n                const size_t sourceFrame = countIn > controlDelay ? countIn - controlDelay : 0;\n                if (nextFreqFrame <= sourceFrame) {')
    code=code.replace('if (nextFreqFrame < countIn + thisBlockSize) {','if (countIn >= controlDelay && nextFreqFrame < sourceFrame + thisBlockSize) {').replace('thisBlockSize = nextFreqFrame - countIn;','thisBlockSize = nextFreqFrame - sourceFrame;')
    # R3 may expose extra drain samples after dynamic ratios. Retrieve them all
    # but publish only the requested source-duration clock, never an extended tail.
    needle='            ts.retrieve(cbuf, thisBlockSize);\n\n            countOut += thisBlockSize;'
    assert code.count(needle)==1
    code=code.replace(needle,'            ts.retrieve(cbuf, thisBlockSize);\n            const size_t ideal = size_t(llround(sfinfo.frames * ratio));\n            if (realtime) thisBlockSize = int(std::min(size_t(thisBlockSize), ideal > countOut ? ideal - countOut : size_t(0)));\n            countOut += thisBlockSize;')
    main.write_text(code)
    for name in ['RubberBandStretcher.h','RubberBandLiveShifter.h']:
        header=source/'rubberband'/name;header.write_text(header.read_text().replace('#define RUBBERBAND_VERSION "4.0.0"',f'#define RUBBERBAND_VERSION "{VERSION}"'))
    out=BUILD/'bin';out.mkdir(exist_ok=True)
    sndfile=ROOT/'AudioEngine/.venv/lib/python3.13/site-packages/_soundfile_data/libsndfile_arm64.dylib'
    if not sndfile.exists():raise RuntimeError('Build requires the existing standalone libsndfile runtime')
    shutil.copy2(sndfile,out/'libsndfile.1.dylib')
    include=os.environ.get('AUTOMIX_SNDFILE_INCLUDE','/opt/homebrew/include')
    subprocess.run(['clang++','-std=c++17','-O2','-arch','arm64','-mmacosx-version-min=14.0','-I'+include,str(main),str(source/'single/RubberBandSingle.cpp'),str(out/'libsndfile.1.dylib'),'-framework','Accelerate','-framework','CoreFoundation','-lpthread','-Wl,-rpath,@loader_path','-o',str(out/'rubberband')],check=True)
    subprocess.run(['install_name_tool','-id','@rpath/libsndfile.1.dylib',str(out/'libsndfile.1.dylib')],check=True)
    for file in ['libsndfile.1.dylib','rubberband']:subprocess.run(['codesign','--force','--sign','-',str(out/file)],check=True)
    version=subprocess.run([str(out/'rubberband'),'--version'],capture_output=True,text=True,check=True)
    assert VERSION in version.stdout+version.stderr
    metadata={'id':'rubberband','version':VERSION,'dspRevision':4,'binarySHA256':hashlib.sha256((out/'rubberband').read_bytes()).hexdigest(),'librarySHA256':hashlib.sha256((out/'libsndfile.1.dylib').read_bytes()).hexdigest(),'sourceSHA256':SOURCE_SHA,'upstreamCommit':UPSTREAM_COMMIT,'floatOutputPreservesHeadroom':True}
    (out/'backend.json').write_text(json.dumps(metadata,indent=2)+'\n')
    legal=ROOT/'licenses/rubberband';legal.mkdir(parents=True,exist_ok=True);shutil.copy2(source/'COPYING',legal/'COPYING')
    print(json.dumps(metadata,indent=2))
if __name__=='__main__':main()
