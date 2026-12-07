# The Vagrantfile inside every Windows box: WinRM over HTTP as the vagrant user, logged on to
# with Negotiate (NTLM), Vagrant's default, as the build does, and the devices Windows has drivers
# for out of the box.
Vagrant.configure("2") do |config|
  config.vm.guest = :windows
  config.vm.communicator = "winrm"
  config.winrm.username = "vagrant"
  config.winrm.password = "vagrant"
  config.winrm.transport = :negotiate
  config.vm.boot_timeout = 900
  config.windows.halt_timeout = 30
  config.vm.network :forwarded_port, guest: 3389, host: 3389, id: "rdp", auto_correct: true

  config.vm.provider :libvirt do |v|
    v.driver = "kvm"
    v.disk_bus = "ide"
    v.nic_model_type = "e1000e"
    v.memory = 4096
    v.cpus = 2
  end
  config.vm.provider :virtualbox do |v|
    v.memory = 4096
    v.cpus = 2
  end
  config.vm.provider :vmware_desktop do |v|
    v.vmx["memsize"] = "4096"
    v.vmx["numvcpus"] = "2"
  end
  config.vm.provider :hyperv do |v|
    v.memory = 4096
    v.cpus = 2
  end
end
