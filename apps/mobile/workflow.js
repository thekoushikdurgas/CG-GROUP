const units = ['packages','weight_g','length_mm','width_mm','height_mm']
const stops = ['pickup','delivery']

function parseIST(value) {
  if (!/^\d{4}-\d\d-\d\d \d\d:\d\d$/.test(value)) throw Error('Use YYYY-MM-DD HH:mm in Indian time.')
  const date = new Date(value.replace(' ', 'T') + ':00Z')
  if (isNaN(+date) || date.toISOString().slice(0,16).replace('T',' ') !== value) throw Error('Enter a valid date and time.')
  return new Date(+date - 330 * 60000).toISOString()
}

function localTime(value) {
  return value ? new Date(Date.parse(value) + 330 * 60000).toISOString().slice(0,16).replace('T',' ') : ''
}

function restore(row) {
  if ((row.cargo_items || []).length > 1) throw Error('This draft has multiple cargo lines. Use the web workflow to avoid losing items.')
  const fields = {category_id: row.category_id || '', requirements: row.requirements || ''}
  for (const name of stops) {
    for (const key of ['address_line','contact_name','phone']) fields[name+'_'+key] = row[name]?.[key] || ''
    fields[name+'_at'] = localTime(row[name+'_at'])
  }
  for (const key of [...units,'goods','handling']) fields[key] = String(row.cargo_items?.[0]?.[key] ?? '')
  return fields
}

function payload(fields, step, now = Date.now()) {
  const out = {}
  const read = key => (fields[key] || '').trim()
  for (const name of stops.slice(0,step)) {
    const address_line = read(name+'_address_line'), contact_name = read(name+'_contact_name')
    const phone = read(name+'_phone').replace(/[ -]/g,'')
    if (!address_line || !contact_name) throw Error('Enter the '+name+' address and contact.')
    if (!/^\+?[0-9]{7,15}$/.test(phone)) throw Error('Enter a valid '+name+' phone with 7 to 15 digits.')
    out[name] = { address_line, contact_name, phone }
    out[name+'_at'] = parseIST(read(name+'_at'))
  }
  if (Date.parse(out.pickup_at) <= now) throw Error('Choose a future pickup time.')
  if (out.delivery_at && out.delivery_at <= out.pickup_at) throw Error('Delivery must follow pickup.')
  if (step >= 3) {
    const item = { goods: read('goods') }
    if (!item.goods) throw Error('Describe the goods.')
    for (const key of units) {
      const value = read(key)
      if (!/^[1-9]\d*$/.test(value) || Number(value) > 2147483647) throw Error('Enter a positive whole number for '+key.replace('_',' ')+'.')
      item[key] = Number(value)
    }
    if (read('handling')) item.handling = read('handling')
    out.cargo_items = [item]
  }
  if (step >= 4) {
    if (!fields.category_id) throw Error('Choose an available category.')
    out.category_id = fields.category_id
    if (read('requirements')) out.requirements = read('requirements')
  }
  return out
}

module.exports = { payload, restore, parseIST }
