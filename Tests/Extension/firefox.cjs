// Run after editing Extension/Chromium to regenerate the Firefox build.
const fs=require('node:fs'), path=require('node:path');
const root=path.resolve(__dirname,'../../Extension');
const base=path.join(root,'Chromium'), ff=path.join(root,'Firefox');
fs.mkdirSync(ff,{recursive:true});
const manifest=JSON.parse(fs.readFileSync(path.join(base,'manifest.json'),'utf8'));
delete manifest.key;
delete manifest.minimum_chrome_version;
manifest.background={scripts:['core.js','worker.js']};
manifest.browser_specific_settings={gecko:{id:'tidefetch@tidefetch.net',strict_min_version:'140.0',data_collection_permissions:{required:['none']}}};
for(const file of fs.readdirSync(base)) {
  if(file==='manifest.json') fs.writeFileSync(path.join(ff,file),JSON.stringify(manifest,null,2)+'\n');
  else if(/\.(png|css|js|html)$/.test(file))fs.copyFileSync(path.join(base,file),path.join(ff,file));
}
