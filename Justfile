asm8080 := "bunx --bun --no-install asm8080"

default: verify test

install:
    bun install --frozen-lockfile

# build/pms.bin, .pki, .lst, .sym
build: install
    mkdir -p build
    {{asm8080}} src/pms.asm -l -o build
    {{asm8080}} src/pms.asm --format pki -o build

# byte-for-byte comparison with the published program
verify: build
    cmp build/pms.pki original/PMS.PKI
    @echo "identical to original/PMS.PKI"

# behaviour, sound, and the same with every routine moved
test: install
    bun test

# a score to a WAV file: just wav scores/chords.txt
wav score: install
    mkdir -p build
    bun tools/render.ts {{score}} build/{{file_stem(score)}}.wav

clean:
    rm -rf build node_modules
