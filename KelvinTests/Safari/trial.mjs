// A disposable relying party for QA. No account, network calls, logs or durable browser storage.
const requireValue = ok => { if (!ok) throw new Error('validation') }
const hash = async data => new Uint8Array(await crypto.subtle.digest('SHA-256', data))
const random = () => crypto.getRandomValues(new Uint8Array(32))
const same = (a, b) => a.length === b.length && a.every((v, i) => v === b[i])
const challengeID = data => btoa(String.fromCharCode(...data)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')

// WebAuthn returns an ASN.1 DER ECDSA signature. WebCrypto verifies fixed-width r || s.
export function signatureBytes(input) {
    const der = new Uint8Array(input)
    requireValue(der[0] === 48 && der.length >= 8 && der.length <= 72 && der[1] === der.length - 2)
    const result = new Uint8Array(64)
    let cursor = 2
    for (const offset of [0, 32]) {
        requireValue(der[cursor++] === 2)
        const size = der[cursor++]
        requireValue(size > 0 && size <= 33 && cursor + size <= der.length && der[cursor] < 128)
        const skip = der[cursor] === 0 ? 1 : 0
        if (skip) requireValue(size > 1 && der[cursor + 1] >= 128)
        requireValue(size - skip <= 32)
        result.set(der.slice(cursor + skip, cursor + size), offset + 32 - size + skip)
        cursor += size
    }
    requireValue(cursor === der.length)
    return result
}

async function checked(credential, known, challenge, create) {
    requireValue(credential?.type === 'public-key')
    const reply = credential.response
    const client = JSON.parse(new TextDecoder().decode(reply.clientDataJSON))
    requireValue(client.type === (create ? 'webauthn.create' : 'webauthn.get'))
    requireValue(client.origin === known.origin && client.crossOrigin !== true && client.challenge === challengeID(challenge))
    const auth = new Uint8Array(create ? reply.getAuthenticatorData() : reply.authenticatorData)
    requireValue(auth.length >= 37 && same(auth.slice(0, 32), await hash(new TextEncoder().encode(known.rp))))
    requireValue((auth[32] & 0x1d) === 0x1d && !!(auth[32] & 0x40) === create)
    return auth
}

export async function remember(credential, known, challenge) {
    const auth = await checked(credential, known, challenge, true)
    const id = new Uint8Array(credential.rawId)
    requireValue(credential.response.getPublicKeyAlgorithm() === -7 && id.length === 32)
    requireValue(auth[53] === 0 && auth[54] === id.length && same(auth.slice(55, 55 + id.length), id))
    const key = await crypto.subtle.importKey('spki', credential.response.getPublicKey(),
        { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify'])
    return { ...known, key, id }
}

export async function checkAssertion(credential, known, challenge) {
    const auth = await checked(credential, known, challenge, false)
    requireValue(same(new Uint8Array(credential.rawId), known.id))
    const reply = credential.response
    requireValue(same(new Uint8Array(reply.userHandle), known.handle))
    const signed = new Uint8Array(auth.length + 32)
    signed.set(auth)
    signed.set(await hash(reply.clientDataJSON), auth.length)
    requireValue(await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' },
        known.key, signatureBytes(reply.signature), signed))
}

function launch() {
    if (self !== top || location.protocol !== 'https:' || !window.PublicKeyCredential) return
    const { hostname: rp, origin } = location
    const handle = random()
    const name = 'Kelvin QA ' + challengeID(handle).slice(0, 8)
    const [create, verify, exclude, result] = ['create', 'verify', 'exclude', 'result'].map(id => document.getElementById(id))
    let known, busy = false
    function update() {
        create.disabled = busy || !!known
        verify.disabled = exclude.disabled = busy || !known
    }
    async function run(mode) {
        if (busy) return
        busy = true
        update()
        result.textContent = 'Ожидание ответа устройства…'
        try {
            const challenge = random()
            const list = known ? [{ type: 'public-key', id: known.id }] : []
            if (mode === 'verify') {
                const response = await navigator.credentials.get({ publicKey: {
                    challenge, rpId: rp, allowCredentials: list, userVerification: 'required'
                } })
                await checkAssertion(response, known, challenge)
                result.textContent = 'Подпись подтверждена для созданного ключа.'
            } else {
                const response = await navigator.credentials.create({ publicKey: {
                    challenge, rp: { id: rp, name: 'Kelvin QA' },
                    user: { id: handle, name, displayName: name },
                    pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
                    authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
                    attestation: 'none', excludeCredentials: list
                } })
                if (mode === 'exclude') {
                    result.textContent = 'Ошибка проверки. Создан второй ключ. Удалите оба тестовых ключа.'
                } else {
                    known = await remember(response, { origin, rp, handle }, challenge)
                    result.textContent = 'Регистрация проверена. Закройте Kelvin, откройте его снова и проверьте вход.'
                }
            }
        } catch (error) {
            result.textContent = mode === 'exclude' && error.name === 'InvalidStateError'
                ? 'Получен ожидаемый отказ в повторной регистрации.'
                : 'Проверка не завершена. Повторите попытку и проверьте выбранный менеджер.'
        } finally { busy = false; update() }
    }
    create.onclick = () => run('create')
    verify.onclick = () => run('verify')
    exclude.onclick = () => run('exclude')
    result.textContent = name
    update()
}

if (typeof document !== 'undefined') launch()
