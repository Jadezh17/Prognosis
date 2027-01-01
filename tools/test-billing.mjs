// Runs the billing function against a pretend Stripe and database. No network, no keys.
// node --experimental-strip-types tools/test-billing.mjs
import crypto from 'node:crypto'; import fs from 'node:fs'; import assert from 'node:assert/strict';
const WH='whsec_test', E={STRIPE_SECRET_KEY:'sk_test_x',STRIPE_WEBHOOK_SECRET:WH,SUPABASE_URL:'https://db.test',SUPABASE_SECRET_KEYS:'{"default":"sb_secret_x"}',SUPABASE_PUBLISHABLE_KEYS:'{"default":"sb_publishable_x"}'};
let handler; globalThis.Deno={env:{get:k=>E[k]},serve:f=>{handler=f}};
const A='11111111-1111-4111-8111-111111111111',B='22222222-2222-4222-8222-222222222222';
const users={A:{id:A,email:'a@x.au',app_metadata:{stripe_tester:true}},B:{id:B,email:'b@x.au',app_metadata:{}}};
const rows={},subs={},prices=[],customers={},sessions=[],cfgs=[]; let n=0; const now=()=>Math.floor(Date.now()/1000), DAY=86400;
const J=(b,s=200)=>new Response(JSON.stringify(b),{status:s});
globalThis.fetch=async(url,o={})=>{const u=new URL(url),p=u.pathname,body=o.body;
 if(u.host==='db.test'){ if(p==='/auth/v1/user'){const k=o.headers.Authorization.slice(7);return users[k]?J(users[k]):J({},401);}
  if(p.startsWith('/auth/v1/admin/users/')){const x=Object.values(users).find(x=>p.endsWith(x.id));return x?J(x):J({},404);}
  if(o.method==='GET'){const r=rows[u.searchParams.get('user_id').slice(3)];return J(r?[r]:[]);}
  const r=JSON.parse(body); rows[r.user_id]={status:'inactive',cancels:false,...rows[r.user_id],...r}; return new Response('',{status:201}); }
 const q=new URLSearchParams(o.method==='POST'?body:u.search), path=p.slice(4);
 if(path==='prices'){ if(o.method==='GET')return J({data:prices.filter(x=>x.lookup_key===q.get('lookup_keys[]'))}); const x={id:'price_'+ ++n,...Object.fromEntries(q)};prices.push(x);return J(x);}
 if(path==='customers'){const c={id:'cus_'+ ++n};customers[c.id]=c;return J(c);}
 if(path.startsWith('customers/')){const c=customers[path.slice(10)];return c?J(c):J({error:{code:'resource_missing'}},404);}
 if(path==='subscriptions')return J({data:Object.values(subs).filter(s=>s.customer===q.get('customer'))});
 if(path.startsWith('subscriptions/'))return J(subs[path.slice(14)]);
 if(path==='checkout/sessions'){ if(o.method==='GET')return J({data:sessions.filter(s=>s.status==='open'&&s.customer===q.get('customer'))}); const s={id:'cs_'+ ++n,status:'open',url:'https://checkout.stripe.com/c/'+n,...Object.fromEntries(q)};sessions.push(s);return J(s);}
 if(path.endsWith('/expire')){sessions.find(s=>path.includes(s.id)).status='expired';return J({});}
 if(path==='billing_portal/configurations'){ if(o.method==='GET')return J({data:cfgs}); const c={id:'bpc_1',metadata:{app:q.get('metadata[app]')},q:Object.fromEntries(q)};cfgs.push(c);return J(c);}
 if(path==='billing_portal/sessions')return J({url:'https://billing.stripe.com/p/x',customer:q.get('customer')}); throw Error('unexpected '+url);};
await import('../supabase/functions/billing/index.ts');
const call=async(b,who)=>{const r=await handler(new Request('https://f/functions/v1/billing',{method:'POST',headers:who?{authorization:'Bearer '+who}:{},body:JSON.stringify(b)}));return [r.status,await r.json()];};
const event=async(type,object,{live=false,sec=WH,t=now(),tamper}={})=>{const b=JSON.stringify({type,livemode:live,data:{object}});const v=crypto.createHmac('sha256',sec).update(t+'.'+b).digest('hex');
 const r=await handler(new Request('https://f/functions/v1/billing/webhook',{method:'POST',headers:{'stripe-signature':`t=${t},v1=${v}`},body:tamper?b.replace('sub_1','sub_9'):b}));return [r.status,(await r.json())];};
const access=id=>{const r=rows[id];return !!r&&['active','trialing','past_due','comp'].includes(r.status)&&(!r.current_period_end||Date.parse(r.current_period_end)>Date.now());};
const test=async(name,f)=>{await f();console.log('ok  '+name);};

await test('site and function agree on prices',()=>{const h=fs.readFileSync(new URL('../index.html',import.meta.url),'utf8'),f=fs.readFileSync(new URL('../supabase/functions/billing/index.ts',import.meta.url),'utf8');
 for(const k of['monthly','half','yearly']){const a=h.match(new RegExp(k+':\\s*\\{price:(\\d+),\\s*months:(\\d+)')),b=f.match(new RegExp(k+': \\{ name: "[^"]+", cents: (\\d+), months: (\\d+)'));assert.equal(a[1]*100,+b[1]);assert.equal(a[2],b[2]);}});
await test('signed-out and ordinary accounts cannot start a test checkout',async()=>{assert.equal((await call({action:'checkout',plan:'monthly'}))[0],401);assert.equal((await call({action:'checkout',plan:'monthly'},'B'))[0],403);});
await test('unknown plans are refused',async()=>{for(const p of['free','constructor','__proto__'])assert.equal((await call({action:'checkout',plan:p},'A'))[0],400);});
await test('checkout uses the right price for all three plans',async()=>{for(const[k,c,i,m]of[['monthly','1500','month','1'],['half','7200','month','6'],['yearly','12000','year','1']]){const[s,r]=await call({action:'checkout',plan:k},'A');assert.equal(s,200);assert.match(r.url,/^https:\/\/checkout\.stripe\.com\//);assert.equal(sessions.at(-1)['managed_payments[enabled]'],'false');const p=prices.find(x=>x.id===sessions.at(-1)['line_items[0][price]']);assert.deepEqual([p.unit_amount,p['recurring[interval]'],p['recurring[interval_count]'],p.currency],[c,i,m,'aud']);}});
await test('prices are reused and only the newest checkout stays open',async()=>{await call({action:'checkout',plan:'monthly'},'A');assert.equal(prices.length,3);assert.equal(Object.keys(customers).length,1);assert.equal(sessions.filter(s=>s.status==='open').length,1);});
const cus=rows[A].stripe_customer_id;
const mk=(id,uid,o={})=>subs[id]={id,customer:cus,livemode:false,status:'active',metadata:{user_id:uid,plan:'monthly'},cancel_at_period_end:false,items:{data:[{current_period_start:now(),current_period_end:now()+30*DAY}]},...o};
await test('opening checkout alone gives no access',()=>assert.equal(access(A),false));
mk('sub_1',A);
await test('forged, tampered and old events are refused',async()=>{const o={id:'sub_1'};assert.equal((await event('customer.subscription.created',o,{sec:'x'}))[0],400);assert.equal((await event('customer.subscription.created',o,{tamper:true}))[0],400);assert.equal((await event('customer.subscription.created',o,{t:now()-900}))[0],400);assert.equal(access(A),false);});
await test('paying unlocks access',async()=>{assert.equal((await event('checkout.session.completed',{subscription:'sub_1'}))[1].result,'saved: active');assert.equal(access(A),true);assert.equal(rows[A].plan,'monthly');});
await test('a repeated event changes nothing',async()=>{await event('customer.subscription.created',{id:'sub_1'});assert.equal(access(A),true);});
await test('a subscriber cannot buy a second plan',async()=>assert.equal((await call({action:'checkout',plan:'yearly'},'A'))[0],409));
await test('manage link opens for subscribers only, cancelling at period end',async()=>{const[s,r]=await call({action:'portal'},'A');assert.equal(s,200);assert.match(r.url,/billing\.stripe\.com/);assert.equal(cfgs[0].q['features[subscription_cancel][mode]'],'at_period_end');users.B.app_metadata.stripe_tester=true;assert.equal((await call({action:'portal'},'B'))[0],404);users.B.app_metadata={};});
await test('cancelling keeps access until the paid period ends',async()=>{subs.sub_1.cancel_at_period_end=true;await event('customer.subscription.updated',{id:'sub_1'});assert.equal(access(A),true);assert.equal(rows[A].cancels,true);});
await test('access stops when the plan ends',async()=>{subs.sub_1.status='canceled';await event('customer.subscription.deleted',{id:'sub_1'});assert.equal(access(A),false);});
await test('failed renewal keeps 7 days, not a whole new period',async()=>{mk('sub_2',A,{status:'past_due',items:{data:[{current_period_start:now(),current_period_end:now()+365*DAY}]}});await event('invoice.payment_failed',{parent:{subscription_details:{subscription:'sub_2'}}});assert.equal(access(A),true);const d=(Date.parse(rows[A].current_period_end)-Date.now())/864e5;assert.ok(d>6.9&&d<7.1);subs.sub_2.items.data[0].current_period_start=now()-8*DAY;await event('invoice.payment_failed',{subscription:'sub_2'});assert.equal(access(A),false);});
await test('fixing the card restores access',async()=>{subs.sub_2.status='active';await event('invoice.paid',{parent:{subscription_details:{subscription:'sub_2'}}});assert.equal(access(A),true);});
await test('a late event for an old plan cannot remove a new one',async()=>{await event('customer.subscription.deleted',{id:'sub_1'});assert.equal(access(A),true);});
await test('a declined first payment gives no access',async()=>{delete rows[A];mk('sub_3',A,{status:'incomplete'});await event('customer.subscription.created',{id:'sub_3'});assert.equal(access(A),false);});
await test('test payments never unlock ordinary accounts',async()=>{mk('sub_4',B);assert.equal((await event('customer.subscription.created',{id:'sub_4'}))[1].result,'ignored: test payment');assert.equal(access(B),false);});
await test('events from the other Stripe mode are ignored',async()=>assert.equal((await event('customer.subscription.created',{id:'sub_4'},{live:true}))[1].result,'ignored: wrong mode'));
await test('after going live, a test customer is replaced and ordinary accounts can pay',async()=>{E.STRIPE_SECRET_KEY='sk_live_x';rows[B]={user_id:B,status:'inactive',stripe_customer_id:'cus_gone'};assert.equal((await call({action:'checkout',plan:'half'},'B'))[0],200);assert.notEqual(rows[B].stripe_customer_id,'cus_gone');mk('sub_5',B,{livemode:true});await event('checkout.session.completed',{subscription:'sub_5'},{live:true});assert.equal(access(B),true);});
console.log('all passed');
