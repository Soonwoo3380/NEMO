"""Transport checks for complete PNG/JPEG frames prepared by ImageIO."""
import base64
import binascii

PNG=b"\x89PNG\r\n\x1a\n"
JPEG=b"\xff\xd8\xff"

def image_mime(encoded):
    if not isinstance(encoded,str) or not 16<=len(encoded)<=42_666_668:
        return None
    try:
        header=base64.b64decode(encoded[:12],validate=True)
    except (ValueError,binascii.Error):
        return None
    if header.startswith(PNG): return "image/png"
    if header.startswith(JPEG): return "image/jpeg"

def valid_image(encoded):
    mime=image_mime(encoded)
    if not mime: return False
    try:
        data=base64.b64decode(encoded,validate=True)
    except (ValueError,binascii.Error):
        return False
    return len(data)<32_000_000 and data.endswith(b"IEND\xaeB\x60\x82" if mime=="image/png" else b"\xff\xd9")

def google_images_enabled(conf):
    # Earlier 'google' configurations authorized only redacted thumbnails.
    return conf.get("NEMO_REVERSE_SEARCH")=="google-original" and bool(conf.get("NEMO_GOOGLE_VISION_KEY"))
