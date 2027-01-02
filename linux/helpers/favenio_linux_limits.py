"""Gemeinsame Grenzen der isolierten Linux-Bilddecoder."""

# Glycin-Lader brauchen auch bei kleinen Bildern mehr virtuellen Adressraum.
DECODER_ADDRESS_SPACE_BYTES = 1536 * 1024**2


def decoder_environment(environment):
    # Auf Hosts mit vielen CPUs können Rayon-Threads und glibc-Arenen das
    # Adressraumlimit schon vor dem eigentlichen Glycin-Decodieren belegen.
    # Begrenzen nur die Umgebung des GdkPixbuf-Kindprozesses.
    result = dict(environment, MALLOC_ARENA_MAX='2', RAYON_NUM_THREADS='2')
    name = 'glibc.malloc.arena_max='
    tunables = result.get('GLIBC_TUNABLES', '').split(':')
    preserved = [value for value in tunables if value and not value.startswith(name)]
    result['GLIBC_TUNABLES'] = ':'.join([*preserved, name + '2'])
    return result
