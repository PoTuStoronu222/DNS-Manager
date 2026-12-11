(function(){
  'use strict';
  var command=document.getElementById('ssh-command'), button=document.getElementById('copy-command'), status=document.getElementById('copy-status');
  if(!command||!button||!status)return;
  button.hidden=false;
  button.addEventListener('click',async function(){
    try{
      await navigator.clipboard.writeText(command.textContent);
      status.textContent=button.dataset.copied;
    }catch(error){
      var range=document.createRange(), selection=window.getSelection();
      if(selection){range.selectNodeContents(command);selection.removeAllRanges();selection.addRange(range);}
      status.textContent=button.dataset.fallback;
    }
  });
}());
