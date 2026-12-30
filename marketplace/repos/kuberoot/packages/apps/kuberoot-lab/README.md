# kuberoot Lab

Five exercises that run the code of kuberoot and kubepkg in the browser. Each has a goal and a button that checks what you have reached.

| Exercise | What you do | Whose code it runs |
|---|---|---|
| Three machines, three new disks | Give every machine of a running cluster an empty disk without losing the cluster | the plan of kuberoot-provisioner |
| What a package may ask for | Write requirements that leave other software alone | kubepkg's resolver |
| One message, not a hundred | Write the condition under which an overheating pump is reported, once | the decoding and the routes of the iot distribution |
| A release that breaks some stores | Roll out a version that has a mistake so that few stores get it | the rollout plan of the fleet center |
| A router made of resources | Publish a website and keep guests out of the office | the checks and the ruleset of the router distribution |

The code is compiled to WebAssembly from this repository. The machines, the devices and their clocks are simulated in the browser tab, and each page says which. Nothing is loaded from other hosts, and your progress stays in your browser.

Leave `host` empty to reach the labs through the Service `kuberoot-lab-<name>`, or set it to publish them through an Ingress.
