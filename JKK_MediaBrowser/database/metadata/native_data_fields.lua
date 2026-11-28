-- @noindex
-- REAPER DATA fields populated from REAL embedded media tags only.
-- This is a field-to-field mapping, not UCS decoding or filename inference.
-- The same order is used by the writer and the read-only diagnostic.
local fields = {
  {key='t',label='Title',tags={'INFO:INAM','ID3:TIT2','IXML:USER:TRACKTITLE'}},
  {key='a',label='Artist',tags={'INFO:IART','ID3:TPE1','IXML:USER:ARTIST'}},
  {key='b',label='Library',tags={'INFO:IPRD','ID3:TPE2','IXML:USER:LIBRARY'}},
  {key='y',label='Date',tags={'INFO:ICRD','IXML:USER:RELEASEDATE','ID3:TYER'}},
  {key='g',label='Genre',tags={'INFO:IGNR','ID3:TCON'}},
  {key='c',label='Comment',tags={'INFO:ICMT','ID3:COMM'}},
  {key='d',label='Description',tags={'BWF:Description','IXML:USER:DESCRIPTION'}},
}
return {fields=fields}
