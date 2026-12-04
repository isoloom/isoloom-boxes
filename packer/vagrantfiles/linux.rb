# The Vagrantfile inside every Linux box: the settings a Vagrantfile using the box starts from.
Vagrant.configure("2") do |config|
  config.vm.provider :libvirt do |v|
    # The box may be built on a Mac (QEMU with Apple's hypervisor): it runs under KVM.
    v.driver = "kvm"
    v.disk_bus = "virtio"
    v.nic_model_type = "virtio"
  end
end
