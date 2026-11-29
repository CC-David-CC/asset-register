export function encodeBytes(bytes) {
  let binary='';
  for(let offset=0;offset<bytes.length;offset+=8192) binary+=String.fromCharCode(...bytes.subarray(offset,offset+8192));
  return btoa(binary);
}
export function decodeBytes(encoded) {
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(encodeBytes(bytes)!==encoded) throw Error('Invalid attachment encoding.');
  return bytes;
}
