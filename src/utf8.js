/** Count UTF-8 bytes using bounded scratch space, with TextEncoder's lone-surrogate behavior. */
export function createUtf8ByteLength() {
  const encoder = new TextEncoder();
  const chunkLength = 16 * 1024;
  const scratch = new Uint8Array(3 * chunkLength);
  return (text) => {
    if (text.length <= chunkLength) return encoder.encodeInto(text, scratch).written;
    let bytes = 0;
    for (let start = 0; start < text.length; ) {
      let end = Math.min(text.length, start + chunkLength);
      const tail = text.charCodeAt(end - 1);
      if (end < text.length && tail >= 0xd800 && tail <= 0xdbff) end--;
      bytes += encoder.encodeInto(text.slice(start, end), scratch).written;
      start = end;
    }
    return bytes;
  };
}

export const utf8ByteLength = createUtf8ByteLength();
