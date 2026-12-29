import assert from 'node:assert/strict'
import { generateKeyPairSync, randomBytes, sign, createHash } from 'node:crypto'
import { test } from 'node:test'
import { remember, checkAssertion, signatureBytes } from './trial.mjs'

const sha = bytes => createHash('sha256').update(bytes).digest()
function example() {
    const rp = 'qa.example', origin = 'https://' + rp
    const rawId = randomBytes(32), handle = randomBytes(16)
    const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' })
    const client = (challenge, type) => Buffer.from(JSON.stringify({
        type, challenge: challenge.toString('base64url'), origin, crossOrigin: false
    }))
    const create = randomBytes(32)
    const registration = { rawId, type: 'public-key', response: {
        clientDataJSON: client(create, 'webauthn.create'),
        getPublicKey: () => publicKey.export({ format: 'der', type: 'spki' }),
        getPublicKeyAlgorithm: () => -7,
        getAuthenticatorData: () => Buffer.concat([sha(rp), Buffer.of(0x5d), Buffer.alloc(21), Buffer.of(32), rawId])
    } }
    const challenge = randomBytes(32)
    const auth = Buffer.concat([sha(rp), Buffer.of(0x1d), Buffer.alloc(4)])
    const data = client(challenge, 'webauthn.get')
    const signature = sign('sha256', Buffer.concat([auth, sha(data)]), privateKey)
    const assertion = { rawId, type: 'public-key', response: {
        clientDataJSON: data, userHandle: handle, authenticatorData: auth, signature
    } }
    return { registration, create, service: { rp, origin, handle }, assertion, challenge }
}

test('round trip using ephemeral P-256 keys', async () => {
    for (let i = 0; i < 32; i++) {
        const f = example()
        const known = await remember(f.registration, f.service, f.create)
        await checkAssertion(f.assertion, known, f.challenge)
    }
})

test('a different challenge, origin, RP, identity, state or signature never authenticates', async () => {
    const f = example()
    const known = await remember(f.registration, f.service, f.create)
    await assert.rejects(checkAssertion(f.assertion, known, randomBytes(32)))
    await assert.rejects(remember(f.registration, { ...f.service, origin: 'https://other.example' }, f.create))
    for (const change of [{ rp: 'other.example' }, { handle: randomBytes(16) }, { id: randomBytes(32) }]) {
        await assert.rejects(checkAssertion(f.assertion, { ...known, ...change }, f.challenge))
    }
    const reply = f.assertion.response
    for (const bit of [1, 4, 8, 16]) {
        reply.authenticatorData[32] ^= bit
        await assert.rejects(checkAssertion(f.assertion, known, f.challenge))
        reply.authenticatorData[32] ^= bit
    }
    reply.signature[reply.signature.length - 1] ^= 1
    await assert.rejects(checkAssertion(f.assertion, known, f.challenge))
})

test('malformed DER stops the check', () => {
    for (const der of [[], [48, 6, 2, 1, 0, 2, 1, 1], [48, 6, 2, 1, 128, 2, 1, 1],
                       [48, 7, 2, 2, 0, 7, 2, 1, 1], [48, 6, 2, 1, 1, 2, 1, 1, 0]]) {
        assert.throws(() => signatureBytes(der))
    }
})
