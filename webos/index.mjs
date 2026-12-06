import {createAppProjectStore,mountBinaryStudio} from './binary-studio.mjs';
import manifest from './app.json' with {type:'json'};

const projectStore=createAppProjectStore({resource:manifest.id,name:manifest.name,maxBytes:128*1024*1024});

export function mount(host) {
  const session=host.session();
  const view=mountBinaryStudio(host, {
    name:manifest.name,extension:manifest.extension,openExtensions:[manifest.extension],
    browserSession:true,scopedStorage:true,projectStore,showProjectReference:true,
  });
  if (session.public.kind!=='registered') return view;
  const controller=new AbortController();
  const dispose=view.dispose;
  view.dispose=()=>{controller.abort();dispose();};
  view.ready.then(async()=>{
    const context=await host.storage.workspaceFileContext();
    if (!context.valid() || controller.signal.aborted) return;
    const {installStaffPlacement} = await import('./staff-placement.mjs');
    installStaffPlacement(view,context,controller.signal,'asset-register');
    const {installUtilityMetering}=await import('./utility-metering.mjs');
    installUtilityMetering(view,context,controller.signal,host,true);
    const {installPublicWorks}=await import('./public-works.mjs');
    installPublicWorks(view,context,controller.signal,host,true);
    const {installEquipmentService}=await import('./equipment-service.mjs');
    const equipment=installEquipmentService(view,context,controller.signal,true);
    if (host.w.recordContext?.plan) equipment.open(host.w.recordContext.plan);
    const {installWarrantyCallbacks}=await import('./warranty-callbacks.mjs');
    installWarrantyCallbacks(view,context,controller.signal,'assets');
    const {installTeamProjects}=await import('./team-projects.mjs');
    await installTeamProjects(view,context,controller.signal,manifest);
  }).catch(error=>{
    if (!controller.signal.aborted && ![403,404].includes(error.status)) console.warn('Equipment team controls unavailable.',error.message);
  });
  return view;
}
