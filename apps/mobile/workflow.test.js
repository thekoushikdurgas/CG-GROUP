const test = require('node:test')
const assert = require('node:assert/strict')
const {payload, restore, parseIST} = require('./workflow')
const stop = {address_line:'Example stop', contact_name:'Test', phone:'0000000000'}
const row = {pickup:stop, delivery:stop, pickup_at:'2030-01-01T04:30:00.000Z', delivery_at:'2030-01-01T06:30:00.000Z',
  cargo_items:[{goods:'Boxes',packages:1,weight_g:700,length_mm:100,width_mm:90,height_mm:80}],category_id:'sample'}
const fields = restore(row)
test('Indian time, including day boundaries',()=>{
  assert.equal(parseIST('2030-01-01 01:00'),'2029-12-31T19:30:00.000Z')
  assert.throws(()=>parseIST('2030-02-29 08:30'))
})
test('round trip and incremental save',()=>{
  assert.deepEqual(payload(fields,4,0),row)
  assert.deepEqual(payload(fields,1,0),{pickup:stop,pickup_at:row.pickup_at})
})
test('reject bad stops, dates, quantities and missing vehicle',()=>{
  for(const invalid of [{pickup_phone:'a'},{pickup_address_line:' '},{delivery_at:fields.pickup_at},{packages:'0'},{weight_g:'1.5'},{category_id:''}])
    assert.throws(()=>payload({...fields,...invalid},4,0))
  assert.throws(()=>payload(fields,4,Date.parse(row.pickup_at)))
})
test('refuse to truncate multi-line cargo',()=>assert.throws(()=>restore({...row,cargo_items:[...row.cargo_items,...row.cargo_items]})))
